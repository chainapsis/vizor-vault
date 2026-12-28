use super::*;
use std::io::{Read, Write};
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::process::{Command, Stdio};

#[test]
fn signing_authority_ends_at_process_exit() {
    const ROLE: &str = "VAULT_TEST_ROUND_RELAUNCH_ROLE";
    if let Ok(role) = std::env::var(ROLE) {
        // The private socket carries only synthetic fixture handles. Never put
        // them in argv, environment, logs, or a persistent receipt.
        let mut channel = UnixStream::from(std::io::stdin().as_fd().try_clone_to_owned().unwrap());
        // Verify stdin is a socket even after the issuing peer has exited.
        channel.local_addr().unwrap();
        assert!(OWNER.get().is_none());
        assert_eq!(
            crate::vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        match role.as_str() {
            "approved" => {
                let _selection = install_base_selection();
                let begun = begin_payment();
                let binding = review(begun.review()).unwrap().review_binding();
                let lease = approve(begun.review(), binding, NOW_MS).unwrap().lease;
                channel.write_all(&begun.review().0.bytes).unwrap();
                channel.write_all(&lease.0.bytes).unwrap();
            }
            "responded" => {
                let (_, response, _) = publish_base_response(true);
                redisplay(&response, NOW_MS).unwrap();
                assert!(response_frame(&response, 0).is_ok());
                channel.write_all(&response.handle.bytes).unwrap();
                channel.write_all(&response.acknowledgement.bytes).unwrap();
            }
            "reopened" => check_reentry(&mut channel),
            _ => panic!("unexpected relaunch role"),
        }
        return;
    }

    // Each issuer exits with a live owner, without test resets or cancellation.
    // Start the consumer only after both exits, with its own process globals.
    let name = std::thread::current().name().unwrap().to_owned();
    let (sender, receiver) = UnixStream::pair().unwrap();
    for (role, socket) in [
        ("approved", sender.try_clone().unwrap()),
        ("responded", sender),
        ("reopened", receiver),
    ] {
        let result = Command::new(std::env::current_exe().unwrap())
            .args(["--exact", &name])
            .env(ROLE, role)
            .stdin(Stdio::from(OwnedFd::from(socket)))
            .output()
            .unwrap();
        let output = String::from_utf8_lossy(&result.stdout);
        assert!(
            result.status.success() && output.contains("1 passed"),
            "{role}: {output}"
        );
    }
}

fn begin_payment() -> RoundBegin {
    prepare_request(
        retained_round_fixture(RetainedRoundCase::Ordinary).request,
        SpendPolicy::provisional(crate::selected_network()),
        limits(),
    )
    .unwrap()
}

fn check_reentry(channel: &mut UnixStream) {
    let mut read_token = || {
        let mut token = VaultNativeToken::default();
        channel.read_exact(&mut token.bytes).unwrap();
        token
    };
    let old_review = RoundReviewHandle(read_token());
    let old_lease = RoundLease(read_token());
    let old_response = RoundResponseHandle {
        handle: read_token(),
        acknowledgement: read_token(),
    };
    assert!(matches!(
        review(&old_review),
        Err(VaultNativeStatus::ViewingUnavailable)
    ));
    assert!(matches!(
        redisplay(&old_response, NOW_MS),
        Err(VaultNativeStatus::ViewingStale)
    ));
    assert!(matches!(
        response_frame(&old_response, 0),
        Err(VaultNativeStatus::ViewingStale)
    ));

    let selection = install_base_selection();
    let fresh = begin_payment();
    assert!(fresh.review() != &old_review);
    let binding = review(fresh.review()).unwrap().review_binding();
    assert!(matches!(
        approve(&old_review, binding, NOW_MS),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    let lease = approve(fresh.review(), binding, NOW_MS).unwrap().lease;
    assert!(lease.0 != old_lease.0);
    assert!(matches!(
        finish(old_lease, selection.payload.as_slice(), NOW_MS),
        Err(VaultNativeStatus::InvalidLease)
    ));
    let response = finish(lease, selection.payload.as_slice(), NOW_MS)
        .unwrap()
        .response;
    assert!(response.handle != old_response.handle);
    assert!(response.acknowledgement != old_response.acknowledgement);
    assert!(matches!(
        redisplay(&old_response, NOW_MS),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert!(matches!(
        response_frame(&old_response, 0),
        Err(VaultNativeStatus::InvalidHandle)
    ));
    assert!(redisplay(&response, NOW_MS).is_ok());
    assert_eq!(response_frame(&response, 0).unwrap().index(), 0);
    terminal_cancel(fresh.terminal_cancel()).unwrap();
}
