use crate::server::{create_tcp_connection, ConnectionMeta, ServerPtr};
use base::config::keys;
use hbb_common::{
    anyhow::{anyhow, ensure},
    bytes::Bytes,
    config::{self, Config, CONNECT_TIMEOUT},
    log,
    protobuf::Message,
    rendezvous_proto::IdPk,
    sodiumoxide::crypto::{generichash, sign},
    timeout, tokio, ResultType, Stream,
};
use iroh::{
    endpoint::{presets, Incoming},
    Endpoint, SecretKey,
};
use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

fn enabled() -> bool {
    Config::get_bool_option(keys::OPTION_ALLOW_IROH)
        && !Config::get_bool_option("stop-service")
        && !Config::is_proxy()
        && !config::use_ws()
        && !crate::platform::installing_service()
}

pub(super) fn host_key() -> ResultType<SecretKey> {
    // A stable, separate key without another secret file or a second rotation lifecycle.
    let (sk, _) = Config::get_key_pair();
    ensure!(
        sk.len() == sign::SECRETKEYBYTES,
        "Invalid RustDesk signing key"
    );
    let digest = generichash::hash(b"rustdesk/iroh/endpoint/v1", Some(32), Some(&sk))
        .map_err(|_| anyhow!("Cannot derive iroh endpoint key"))?;
    Ok(SecretKey::from_bytes(digest.as_ref().try_into()?))
}

pub(crate) fn public_id() -> Option<String> {
    match host_key() {
        Ok(key) => Some(key.public().to_string()),
        Err(err) => {
            log::trace!("iroh identity: {err}");
            None
        }
    }
}

fn identity(endpoint: &Endpoint) -> ResultType<Bytes> {
    let data = IdPk {
        id: Config::get_id(),
        pk: Config::get_key_pair().1.into(),
        ..Default::default()
    }
    .write_to_bytes()?;
    // The pinned EndpointId replaces the rendezvous signing root for this route.
    let mut signed = endpoint.secret_key().sign(&data).to_bytes().to_vec();
    signed.extend(data);
    Ok(signed.into())
}

pub(crate) async fn listen(server: ServerPtr) {
    let slots = Arc::new(tokio::sync::Semaphore::new(32));
    loop {
        if enabled() {
            if let Err(err) = run(&server, &slots).await {
                hbb_common::throttled_log!(Duration::from_secs(60), warn, "iroh listener: {err}");
            }
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
}

async fn run(server: &ServerPtr, slots: &Arc<tokio::sync::Semaphore>) -> ResultType<()> {
    let endpoint = super::endpoint_builder(host_key()?, presets::N0)
        .bind()
        .await?;
    while enabled() {
        let incoming = match timeout(1000, endpoint.accept()).await {
            Ok(Some(incoming)) => incoming,
            Ok(None) => break,
            Err(_) => continue,
        };
        let Ok(slot) = slots.clone().try_acquire_owned() else {
            incoming.refuse();
            continue;
        };
        let server = server.clone();
        let endpoint = endpoint.clone();
        tokio::spawn(async move {
            let result = async {
                let (addr, stream) = prepare(&endpoint, incoming).await?;
                drop(slot);
                ensure!(enabled(), "iroh listener disabled");
                serve(server, addr, stream).await
            }
            .await;
            if let Err(err) = result {
                log::trace!("iroh connection ended: {err}");
            }
        });
    }
    endpoint.close().await;
    Ok(())
}

pub(super) async fn prepare(
    endpoint: &Endpoint,
    incoming: Incoming,
) -> ResultType<(SocketAddr, Stream)> {
    let (connection, mut stream) = super::accept(endpoint, incoming).await?;
    let addr = match super::session::remote_ip(&connection) {
        Some(addr) => addr,
        None => {
            ensure!(
                Config::get_option(keys::OPTION_WHITELIST).trim().is_empty(),
                "Cannot verify IP whitelist over iroh relay"
            );
            // Relayed sessions share one admission and login-failure budget.
            SocketAddr::from((Ipv4Addr::UNSPECIFIED, 0))
        }
    };
    timeout(CONNECT_TIMEOUT, stream.send_bytes(identity(endpoint)?)).await??;
    Ok((addr, stream))
}

pub(super) async fn serve(server: ServerPtr, addr: SocketAddr, stream: Stream) -> ResultType<()> {
    let meta = ConnectionMeta {
        is_iroh: true,
        ..Default::default()
    };
    create_tcp_connection(server, stream, addr, true, meta).await
}
