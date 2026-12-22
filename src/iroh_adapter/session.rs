use crate::client::Client;
use hbb_common::{
    anyhow::{ensure, Context},
    config::{Config, CONNECT_TIMEOUT},
    sodiumoxide::crypto::sign,
    timeout, tokio, ResultType, Stream,
};
use iroh::{
    address_lookup::{DnsAddressLookup, PkarrResolver},
    endpoint::{presets, Connection},
    Endpoint, EndpointId, TransportAddr,
};
use std::net::SocketAddr;

pub(crate) struct Session {
    pub stream: Stream,
    pub login_id: String,
    pub pk: Vec<u8>,
    pub remote: Option<SocketAddr>,
}

pub(super) fn remote_ip(connection: &Connection) -> Option<SocketAddr> {
    connection
        .paths()
        .iter()
        .find_map(|path| match path.remote_addr() {
            TransportAddr::Ip(addr) if path.is_selected() => Some(*addr),
            _ => None,
        })
}

pub(crate) async fn dial(id: &str, force_relay: bool) -> ResultType<Session> {
    let peer = id
        .parse::<EndpointId>()
        .context("Invalid iroh EndpointId")?;
    ensure!(
        !force_relay && !Config::is_proxy(),
        "iroh cannot enforce relay-only or proxy mode"
    );
    // A controller only resolves the host. Do not publish its ephemeral ID.
    let endpoint = Endpoint::builder(presets::N0)
        .clear_address_lookup()
        .address_lookup(PkarrResolver::n0_dns())
        .address_lookup(DnsAddressLookup::n0_dns())
        .bind()
        .await?;
    open(endpoint, peer).await
}

pub(super) async fn open(endpoint: Endpoint, peer: EndpointId) -> ResultType<Session> {
    let (connection, mut stream) = match super::connect(&endpoint, peer).await {
        Ok(pair) => pair,
        Err(err) => {
            endpoint.close().await;
            return Err(err);
        }
    };
    // A Stream owns QUIC's halves, but dropping the last Endpoint aborts them.
    let closed = connection.weak_handle().closed();
    tokio::spawn(async move {
        closed.await;
        endpoint.close().await;
    });
    stream.set_max_packet_length(4096);
    let signed = timeout(CONNECT_TIMEOUT, stream.next())
        .await?
        .context("Missing iroh host identity")??;
    let (login_id, _) = crate::decode_id_pk(&signed, &sign::PublicKey(*peer.as_bytes()))?;
    ensure!(
        crate::common::is_valid_untrusted_peer_id(&login_id),
        "Invalid iroh host ID"
    );
    let pk = Client::secure_connection(
        &login_id,
        signed.to_vec(),
        &crate::encode64(peer.as_bytes()),
        &mut stream,
    )
    .await?
    .context("Unverified iroh host key")?;
    ensure!(stream.is_secured(), "Unsecured iroh session");
    stream.set_max_packet_length(usize::MAX);
    Ok(Session {
        stream,
        login_id,
        pk,
        remote: remote_ip(&connection),
    })
}
