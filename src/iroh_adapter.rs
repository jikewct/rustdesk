#[cfg(not(target_os = "ios"))]
pub(crate) mod host;
pub(crate) mod session;

use hbb_common::{
    anyhow::{ensure, Context},
    config::CONNECT_TIMEOUT,
    tcp::FramedStream,
    timeout, tokio, ResultType, Stream,
};
use iroh::{
    endpoint::{presets, Builder, Connection, Incoming, RecvStream, SendStream},
    Endpoint, EndpointId, SecretKey,
};

const ALPN: &[u8] = b"rustdesk/1";
// QUIC only exposes a stream to accept_bi after the first write. RustDesk may
// send its first message from either side, so consume this byte before framing.
const PREFACE: [u8; 1] = [1];

pub fn endpoint_builder(key: SecretKey, preset: impl presets::Preset) -> Builder {
    Endpoint::builder(preset)
        .secret_key(key)
        .alpns(vec![ALPN.to_vec()])
}

pub async fn connect(endpoint: &Endpoint, peer: EndpointId) -> ResultType<(Connection, Stream)> {
    timeout(CONNECT_TIMEOUT, async {
        let connection = endpoint.connect(peer, ALPN).await?;
        let (mut send, recv) = connection.open_bi().await?;
        send.write_all(&PREFACE).await?;
        Ok((connection, framed(endpoint, send, recv)?))
    })
    .await?
}

pub async fn accept(endpoint: &Endpoint, incoming: Incoming) -> ResultType<(Connection, Stream)> {
    timeout(CONNECT_TIMEOUT, async {
        let connection = incoming.await?;
        ensure!(connection.alpn() == ALPN, "unexpected iroh ALPN");
        let (send, mut recv) = connection.accept_bi().await?;
        let mut preface = [0];
        recv.read_exact(&mut preface).await?;
        ensure!(preface == PREFACE, "invalid RustDesk stream preface");
        Ok((connection, framed(endpoint, send, recv)?))
    })
    .await?
}

fn framed(endpoint: &Endpoint, send: SendStream, recv: RecvStream) -> ResultType<Stream> {
    let local_addr = endpoint
        .bound_sockets()
        .into_iter()
        .next()
        .context("iroh endpoint has no bound IP socket")?;
    // The two stream halves keep the QUIC connection alive.
    Ok(Stream::Tcp(FramedStream::from(
        tokio::io::join(recv, send),
        local_addr,
    )))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use iroh::{address_lookup::memory::MemoryLookup, EndpointAddr};

    async fn endpoints(key: SecretKey) -> ResultType<(Endpoint, Endpoint)> {
        let lookup = MemoryLookup::new();
        let host = endpoint_builder(key, presets::Minimal)
            .clear_ip_transports()
            .bind_addr("127.0.0.1:0")?
            .bind()
            .await?;
        lookup
            .add_endpoint_info(EndpointAddr::new(host.id()).with_ip_addr(host.bound_sockets()[0]));
        let client = endpoint_builder(SecretKey::generate(), presets::Minimal)
            .address_lookup(lookup)
            .bind()
            .await?;

        Ok((host, client))
    }

    #[cfg(not(target_os = "ios"))]
    pub(crate) async fn secure_session() -> ResultType<()> {
        use base::message_proto::{message, Message};
        use hbb_common::{config::Config, protobuf::Message as _};

        let (host, client) = endpoints(host::host_key()?).await?;
        let id = host::host_key()?.public();
        let controller = async {
            let mut session = session::open(client, id).await?;
            assert!(session.stream.is_secured());
            assert_eq!(session.login_id, Config::get_id());
            assert_eq!(session.pk, Config::get_key_pair().1);
            assert!(session.remote.unwrap().ip().is_loopback());
            let bytes = session
                .stream
                .next()
                .await
                .context("missing login challenge")??;
            let msg = Message::parse_from_bytes(&bytes)?;
            assert!(matches!(msg.union, Some(message::Union::Hash(_))));
            Ok::<_, hbb_common::anyhow::Error>(())
        };
        let controlled = async {
            let incoming = host.accept().await.context("endpoint closed")?;
            let (addr, stream) = host::prepare(&host, incoming).await?;
            assert!(addr.ip().is_loopback());
            host::serve(crate::server::new_for_test(), addr, stream).await
        };
        timeout(10_000, async {
            tokio::select! {
                result = controller => result,
                result = controlled => {
                    result?;
                    hbb_common::bail!("host closed before login challenge")
                }
            }
        })
        .await??;
        host.close().await;
        Ok(())
    }

    #[tokio::test]
    async fn rejects_identity_signed_by_another_endpoint() -> ResultType<()> {
        use hbb_common::{protobuf::Message as _, rendezvous_proto::IdPk};

        let (host, client) = endpoints(SecretKey::generate()).await?;
        let other = SecretKey::generate();
        let data = IdPk {
            id: "123456789".into(),
            pk: other.public().as_bytes().to_vec().into(),
            ..Default::default()
        }
        .write_to_bytes()?;
        let mut signed = other.sign(&data).to_bytes().to_vec();
        signed.extend(data);
        let impostor = async {
            let (_, mut stream) =
                accept(&host, host.accept().await.context("endpoint closed")?).await?;
            stream.send_bytes(signed.into()).await?;
            Ok::<_, hbb_common::anyhow::Error>(stream)
        };
        let (result, sent) = timeout(10_000, async {
            tokio::join!(session::open(client, host.id()), impostor)
        })
        .await?;
        let _stream = sent?;
        assert!(matches!(result, Err(err) if err.to_string().contains("Signature mismatch")));
        host.close().await;
        Ok(())
    }

    #[tokio::test]
    async fn endpoint_id_round_trip() -> ResultType<()> {
        let (host, client) = endpoints(SecretKey::generate()).await?;
        timeout(10_000, async {
            let ((_, mut outgoing), (peer, mut incoming)) =
                tokio::try_join!(connect(&client, host.id()), async {
                    accept(&host, host.accept().await.context("endpoint closed")?).await
                })?;
            assert_eq!(peer.remote_id(), client.id());
            incoming.send_bytes("hello".into()).await?;
            assert_eq!(&outgoing.next().await.unwrap()?[..], b"hello");
            let payload = vec![42; 128 * 1024];
            outgoing.send_bytes(payload.clone().into()).await?;
            outgoing.send_bytes("end".into()).await?;
            assert_eq!(&incoming.next().await.unwrap()?[..], payload);
            assert_eq!(&incoming.next().await.unwrap()?[..], b"end");
            Ok::<_, hbb_common::anyhow::Error>(())
        })
        .await??;
        client.close().await;
        host.close().await;
        Ok(())
    }
}
