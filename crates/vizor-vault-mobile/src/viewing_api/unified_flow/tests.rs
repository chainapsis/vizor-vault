//! Rust coverage for unified classification, selection mailbox and retirement.

use super::*;
use crate::{OWNER, SessionState, round_api::intake_tests::abi_unified_fragments};
use vizor_vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

const FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
const CAMERA_EFFECTS: u32 = crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE
    | crate::viewing_api::camera::SCAN_SIGNAL_CAMERA_CHANGED;

fn strip_camera(mut result: VaultLifecycleResult) -> VaultLifecycleResult {
    result.effects &= !CAMERA_EFFECTS;
    result.dirty_owners &= !crate::viewing_api::lifecycle::VAULT_DIRTY_CAMERA;
    result
}

fn end_work(ticket: u64) -> VaultNativeStatus {
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    crate::vault_work_end(ticket)
}

fn install_viewing() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();
    let payload = draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap();
    crate::install_viewing_for_test(payload.as_slice());
    payload
}

fn own_address() -> String {
    crate::public_orchard_address(
        selected_network(),
        &vizor_vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
        [0; 11],
    )
    .unwrap()
}

fn start(address_only: bool) -> (u64, VaultLifecycleResult) {
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    let facts = FRONT
        | if address_only {
            VAULT_FACT_ADDRESS_ONLY
        } else {
            0
        };
    let result = crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_SCAN_START, 1, facts, ticket);
    if result.status == VaultNativeStatus::Ok {
        let _ = crate::viewing_api::camera::test_start_flow_camera(
            ticket,
            crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
        );
    }
    (ticket, result)
}

fn fragment(ticket: u64, input: impl AsRef<[u8]>) -> VaultLifecycleResult {
    let text = input.as_ref();
    // SAFETY: The owned string remains readable for this call.
    strip_camera(unsafe { crate::vault_flow_fragment(ticket, text.as_ptr(), text.len()) })
}

fn event(ticket: u64, event: u32, facts: u32) -> VaultLifecycleResult {
    strip_camera(crate::vault_lifecycle_event(event, 2, facts, ticket))
}

fn report(ticket: u64, report: u32, value: u32, extra: u32) -> VaultLifecycleResult {
    strip_camera(crate::vault_unified_report(ticket, report, value, extra))
}

fn selected_event(ticket: u64, event: &str, handle: &str, progress: u64) -> VaultLifecycleResult {
    // SAFETY: The owned strings remain readable for their lengths during this call.
    strip_camera(unsafe {
        crate::vault_flow_selected_event(
            ticket,
            event.as_ptr(),
            event.len(),
            handle.as_ptr(),
            handle.len(),
            progress,
        )
    })
}

fn snapshot(ticket: u64) -> VaultFlowSnapshot {
    crate::vault_unified_flow_snapshot(ticket)
}

fn request_candidate(ticket: u64) -> Zeroizing<Vec<u8>> {
    let fragments = abi_unified_fragments(80);
    assert!(fragments.len() > 1);
    let first = fragments[0].clone();
    let accepted = fragment(ticket, &first);
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let _ = crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_FENCED,
        FRONT,
    );
    let quiet = event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT);
    assert_eq!(quiet.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    first
}

fn address_candidate(ticket: u64, address: &str) {
    let accepted = fragment(ticket, address);
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let closed = event(ticket, LIFECYCLE_UNIFIED_CAMERA_CLOSED, FRONT);
    assert_eq!(closed.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_ADDRESS);
}

fn finish_close(ticket: u64, deliberate: bool, hidden_first: bool) -> u32 {
    let facts = FRONT | if deliberate { VAULT_FACT_DELIBERATE } else { 0 };
    let cancel = strip_camera(crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        facts,
        ticket,
    ));
    if hidden_first {
        let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
    }
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.status, VaultNativeStatus::Ok);
    if !hidden_first {
        let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
    }
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSED);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    cancel.scan_commands()
}

#[test]
fn classification_guidance_dedupes_and_keeps_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_eq!(started.scan_commands(), 0);

    let unsupported = fragment(ticket, "unrelated");
    assert_eq!(unsupported.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_SCANNING);
    assert_eq!(state.guidance, FLOW_CODE_UNSUPPORTED_QR);
    assert_eq!(state.detected_network, 0);
    assert_eq!(fragment(ticket, "still unrelated").scan_commands(), 0);

    let payment = fragment(ticket, "zcash:utest1example?amount=1");
    assert_eq!(payment.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.guidance, FLOW_CODE_PAYMENT_LINK);
    assert_eq!(state.kind, UNIFIED_KIND_NONE);

    let closed = fragment(ticket, " malformed ");
    assert_eq!(closed.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).guidance, FLOW_CODE_ADDRESS_MALFORMED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn a_pir_discovery_address_guides_and_keeps_scanning() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    for address_only in [true, false] {
        for prefix in ["zd1", "zdtest1"] {
            let (ticket, _) = start(address_only);
            let address = format!("{prefix}{}", "q".repeat(2600));
            let scanned = fragment(ticket, address.as_str());
            assert_eq!(scanned.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
            let state = snapshot(ticket);
            assert_eq!(state.phase, UNIFIED_PHASE_SCANNING);
            assert_eq!(state.kind, UNIFIED_KIND_NONE);
            assert_eq!(state.refusal, 0);
            assert_eq!(state.guidance, FLOW_CODE_ADDRESS_PIR_DISCOVERY);
            assert_eq!(fragment(ticket, address.as_str()).scan_commands(), 0);
            let notice = crate::vault_flow_notice(ticket);
            // SAFETY: The buffer is released once below.
            let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
            let text = std::str::from_utf8(text).unwrap();
            assert!(text.contains("\"phase\":\"unsupported\""), "{text}");
            assert!(
                text.contains("\"code\":\"address_pir_discovery\""),
                "{text}"
            );
            assert!(text.contains("\"detectedNetwork\":null"), "{text}");
            // SAFETY: The pointer came from this library and is released once here.
            unsafe { crate::vault_mobile_free(notice) };
            finish_close(ticket, true, false);
        }
    }
}

#[test]
fn overlong_address_guidance_reports_network_and_notice() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let mainnet = r#"u1n36hmjyksrdwc0n4eu740ze2ftv9f5ejeefeyf7jae5jvn5es59u5gzmugrxsr5z3ul4jasctdsfn5snzn5t00xayaklnzh2r2885eq6tff802gdxd4tnj78nf46kl5t72px04tmpp3epe3gdjnuhvs0jcayleu56jhvcss8gsz9yweuz5v50wtkr6zmlr0v6psprrpvcyhmvlm0q3wwjfpzuyzjk7klfl6m6ddlsnfzr6gdjnlhg7p0p7mnmcwrm6zsj50jrwkkkmw3kgl46ancwlwqmklzquanyc45v4unt62xgsem926azpz30t05xdhwxm2leujtqpg4940ysc0p026snfj7q3vfhqxtwhmv8jhac5gvgykua5d0th83zmvvf78klzlslesy4z8feqquvj3a0fcgkp49x7dmy9nayscswp95cv8qnm27pqcaj5vf0uad9pdg39a6xzqu3t5xtruueldz7jrsc992upre2nlzrwtxz2gw3xfxezapt9vglwe2lj3nkds6g6xwjwmpr97krpfu7r8hv7vetwefkfa8w68922a9upt0r7qmdycec4d4ja0qjq7kdtr4qlc2haxdzn63hqrlyj7624v64zmp86wt04xq5tsrkuzx5h6ywlgdrmeuwkjhwa5zg999avhhnug6t5jvlkstlf65h8rxjmnw2267w4vtcn2cqdf4d4s7ty0aa0em3ry8ewygfpw53ejkuqg58kfeyjrr5g63z8lgxzjld3xcpvl0kcw2tyh77xl208xm6yqrlpzvt4cz8g75kavu3ryudnlcy7vzjwelecm2yx6nepe0e79npu7cdv0r4lszr46p3ttrvm90htvdrnepay3zkws5z3pxdyzhcrrfk86xzcx9kn8fqh4a2c5axtn4f9t8dk0hxr8tq0w2qzmja6q6m6yqumehzz5pqkqs0j7ttfq97x5x7fvmp4xnsxj7ryzje46jwy5h4jeu9t6c7pq69yu0vlvr7asmj72yvsvwgvjhs4udxee55qg08pe64wh8ndrpr6geasglkw976umjx2u0gkj888xpwxtpjamq6gp9ma46se0mumst2acvd0x2zg22jrv29zfe3y3dy79vlhthg6ms0m9auadql5v6nmgc07g3c9sg0xtg0lw44q8evu59tf9c0kncx67n2d8kww3cr63qxp2yp5eyq5e52fyj2js8nz0kd7hhw4cckgw6uqythzd8y0uflr4596x687uqs2rv2eyv9h8renj7j4tlm8wehuzapgc6r8warhwmdlxl5x08cuax4fedc0xx88nkv8u3s6ydngrrjw7ht2cm2t6zmst4lffv8ttp0cxpffmdvwm638c0f2gwyg7c0sgk7p"#;
    let mainnet_regtest = r#"uregtest1v34tyc37j7skwuduuetemsfkp79r5mms5vv86aeenzthwca0dt8nx5592q5lfwfpl0y57zpzn8jmg3qswt06w9u9ufh7m5kggl7hesvpw4j4g4ap3dk2f2peanepx622g5my2jv88vzlzjkq4nk735c02kf7mncpk7yqmyuxnh35w6ctk5fvwxgxy654hs8ahg8dpnu4klkwzw8ahtr8dd8k9nryu8zgsylh55zfs6n7pwqlndtnwy3tw3f3sq7yk52zpa3paczv0nu4wtj2a9umd3t2mhaasq02zedfym57eju3tjw5nj2gsnjlnz5pyh90n942ze9j53v8g9fzgl9df7msgjp9lfy9dxe2ujxs9jvwkq0334pkpyjq9a6y5ggxu2l5gylrzkkzsd4lgz6z5tptdj7a9qhpq47qv4x8n6s2nr2acxy4a7hyrap3vjnvw3lrr59grcwzc9chkse6exj4lap8xqff7m3n88krseqxmnsuffdywspysmm4xc830rsuy9xw7dfpdeg3tyvxzkelwkpc3vwf7pqyfj5fqg6dk8xxjtpvdw3tnx3c0w9s508lmx8j2uu8dn2dr8xsh948r37eqkn2c5rjsm7skrlm8h3h3v7hffew3th8s8jkkv7q4f4mgx2scxmqsk78ct0ktaghaltqh88770k85ap5lufm0y6s6ht9kh8r5dc38ade5m64rcxg6ltfqlx92wfqjhn9ua7uhfzpvpe6vmdru5wyr9sxem8hct7k9eg8dnh53t005a4cmn7n6wyyv66lq26pqvsc2djkzt5zpd35n6ml3e3kujc0hm47g8qst7y0hgh77y0f9hyu92xgr8n7kxhp0cc6lmfws0dfynvthmxwgyxtu64ajkmz2zrspzmmt6w6sgkflmduyd0fh48ww6nrvsxt02rnrqsq57gfla5v6n2uaswkzexl90xzq6fnlg5ns60gvm9zzaj3l704etyerls65zmk2p6lh532k3ckjfjsk4nrtd0xvqkeusywdv00nvsngqnr02md9htp6799e2v44lzduptsf3sc6tjh46apsfqnzmjpw5hqdn7shjqfqxrj27uzcfc34katuvyvct936944f4tre25sf5dq5nltenau77m8jxjrmpu0luvja8quq6hj22f0slmkkg7shn529mjprdd6sarf3gka9v04xqsdrk40amzkfxqfnndzfuvgrl4k6rjprfyasrh07yh2v4avzrl3prvalumzm9dxqrsazs5wl2mja27ymd5uu60e2s9uldgqjxky0fqnztkzz8yw56fek0m073gq4ytwkhw8w3x3nrk27hj8pdxcqvl0enmewugt9rs4k2wz6axwetyn94jfxt"#;
    let testnet = r#"utest1yz7ty9qa9zxn3snycjcl3c2vvq22eql2zfkqme4zcqe0660gfeljctwxccxkdf82mkt7utp6qg5fjl2mjlz6rqalfsm9se396lj32fdwd25xfcha8sjknvlj6xux7cq8a5za0xlanc8nngcv5yz7vntafu6h7gasxdeu5ah3fsg9aytvx8d7342t85cu37p0cuwmxm6tgd8mj9n24cxy8u5eahvrkx0fr7c3kavr66nv7uzvyghukmcyvzmsze6l6wfrfmvruwrjkwx9p4n8ycxnt25tkl9jn498cqwf5mk2uyugf9kqvy4xte23meh9htmh905se62nlq9z2n3c36rt5fwrwljxd83eya4xcrc34yakvdcsg76yzl4pq8hcpxyky9564kjkat88pcd74mkgc0jcjmudqpprz4hquhpul8es9mt6mwks07lcwlyvlq88nlq4ezjx8m334n93t0jrucqjsn33g2xpumgkgy3f4zssclnznyvtxtdlcpjey58tq8wz3qmt4qlg209nptw63ked65axnlvrsgyznnjj8zwfu7pp9rnzamsgsu7gphs3jhna7zf5n8nzuk9utzatj84xvt90rm4ls69zhh2emtfstzt2ytx32mste4wd3eqdecu9q3ua8r20d08u7q0zmpe6ldw93vy2lkpk3v7aetdmzf3hc725ar9aaf9xmmx5aml3j2ef4r9w8hleswp9q4gxnmh0yzjyrtnuj70syug8897rl62x5veg8zurnsnvqvkc99923g0vadpqwwz9gyggkjz8gv9mupejde7rkxfhkhnfz7g5xrym9q8pwcm9u2kmkefsj4nytzd0pa2kht85u9x3ewhhd9ftww7csgw7qrdmnvx86ttg35qgq0fsrxacyjnd3x4ekd20d5hnmt68g6tqfap048zpm44d7ah6cfpvhkv63ksafwm3lqpk8q82g2k0h7m9ydf48mtydhrvy6ax6xxalfe67jxu395ftghduaxp4x9f5vjchm0f7gk97pd3q7l0970varp8j4gqxxkedxjhez9g6tnx5em2ch6t88vek0g9mxwgjly4lh54gj7trvtj0vuzkxkccf0j7gtatvc5ju988mh44x6jsekkxj9naec9l9t3vrm3scs7gj7vmavwhu0vky0w856mp33axprdhq4xxgmhe59h98v84s7gjz750yevc24kpnkj98wlrjqqlxagtety6qezy6dy9h06x5ezjkner8jv9vyr5lqhv3h0a2qzv0p92l6fvvzgn6hdx4cqkqygsnnymt8xgafj67864xf3ln3j9p2msd55ummfpszyka4u740jcvymalyaf730l6w9wqzjsv98gkx597ky5w9a5a"#;
    let testnet_regtest = r#"uregtest1f4vgeh7yhejphvdlrkj0t5epyg236myj54jgnhhu0nk8lczaswteu58ketpfyk3yx4dta3va027cmh37n35vhvz6859e7nxg02uqegaklvu6l58gvqmeaaz5axp447t9pfaewgq5qr29tq060c4kq9yalm2gt32l6es96p3nezv962wu93j67z25v5nkwknh0znzymnz94rhznr9utw46kzs4fjtzzg5ynk8ln55206m7xrn03p9dzz6efuntf0kvt32ga9qnm45aajdklct9t00ug5caj2r7qmdy209q0hnlvhhw2x8zj4g3yuh2a5mues6kvwv2zpmpyh6k8exmsscak6r2k4qtjgqfvphtpgs27v9g0vq7kldc0jy3lnj26wl4j5zzn3rvs77l6unwyqwln52qzwsumrnjdftfcr7pe3qfgs90hhzgvn4nvuxefs7gdjl5ysg7wu7rglw7pen5d5qu9hk8e47p9gywwpv09vcd05jcemrajmxefun6w0llparvthh6jee8as3sqhwn3j8zynpxx84jvnpxmes5ku4u7p0y74pj52q4v0txzzfzdmtxcfz04ww0tvgys7yz73590cvnnpvt76ff8uxpw73ne2lddgzd4fuzez45c684f2v6t6ygehlrj8mz05gxndqgyyhc4rj4yfuvfesv87yhzuuqfn8435lfvjlrpdwcqqfykdqmmz2s78p7kf9af0k3zfj02ccm83x0340grnykem3txr84txrj2n7vktlnxr75zsvfmg83zwpx9m6jx2wux08kysncgltpqzq6nfj0ddrnh8edu5kz4hngd423w7q7rza5ymu6p3a8rt0486ujr94sgft8hvw76mluht8yv4mef7xd6594x4lky2fsc3e0nxcj7t5p9s5efmetudh2dz9khsg3efnjwetqagpeutcqjfmhv366j3n2glmmgrk65naeexds97qgsg3h4rdxrll9wtt3xkgghqat5n548y82d9ent5l7rxnkpuhd09vu38yf8l8njqmj6yj2lalwnyc0rh6f35c2mjdcwvf7zdet95g2j7h84gmtmqsyz7908fvflx8sf64n9va2ptewnn0avglu5967fhupyzxfh2kfsfvqr0s7vqug8k07sjqfaav58txcxwwp06w6l2akuej57h3rz9xcqxwv0ysqma56mye8tvtmwltrfag7as70z3pc3n37gvsc8yjc0n5ek533xn7jx8uemrwmvlr20c3uslvwdmp780n4f2kmpump85nmffcrkszxctwf6nw02kzd0ndv2a73hmwlfjhphvlhg36nh9mzu7gu7aykpxu04uqul9685hkpgd7td93z4rlxlu023s9pw77cd"#;
    let (same, same_code, same_network, other, other_network, regtest) =
        if selected_network() == vizor_vault_core::NetworkId::Mainnet {
            (
                mainnet,
                FLOW_CODE_ADDRESS_TOO_LONG,
                1,
                testnet,
                2,
                mainnet_regtest,
            )
        } else {
            (
                testnet,
                FLOW_CODE_ADDRESS_TOO_LONG,
                2,
                mainnet,
                1,
                testnet_regtest,
            )
        };
    let _ = same_code;
    for (fragment_text, code, network, code_name, network_name) in [
        (
            same,
            FLOW_CODE_ADDRESS_TOO_LONG,
            same_network,
            "address_too_long",
            if same_network == 1 {
                "mainnet"
            } else {
                "testnet"
            },
        ),
        (
            other,
            FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK,
            other_network,
            "address_too_long_wrong_network",
            if other_network == 1 {
                "mainnet"
            } else {
                "testnet"
            },
        ),
        (
            regtest,
            FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK,
            3,
            "address_too_long_unavailable_network",
            "regtest",
        ),
    ] {
        let (ticket, started) = start(false);
        assert_eq!(started.status, VaultNativeStatus::Ok);
        let scanned = fragment(ticket, fragment_text);
        assert_eq!(scanned.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
        let state = snapshot(ticket);
        assert_eq!(state.phase, UNIFIED_PHASE_SCANNING);
        assert_eq!(state.kind, UNIFIED_KIND_NONE);
        assert_eq!(state.guidance, code);
        assert_eq!(state.detected_network, network);
        assert_eq!(fragment(ticket, fragment_text).scan_commands(), 0);
        let notice = crate::vault_flow_notice(ticket);
        // SAFETY: The buffer is released once below.
        let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
        let text = std::str::from_utf8(text).unwrap();
        assert!(text.contains("\"phase\":\"unsupported\""), "{text}");
        assert!(
            text.contains(&format!("\"code\":\"{code_name}\"")),
            "{text}"
        );
        assert!(
            text.contains(&format!("\"detectedNetwork\":\"{network_name}\"")),
            "{text}"
        );
        // SAFETY: The pointer came from this library and is released once here.
        unsafe { crate::vault_mobile_free(notice) };
        let empty = crate::vault_flow_notice(ticket);
        assert_eq!(empty.len, 2);
        // SAFETY: The pointer came from this library and is released once here.
        unsafe { crate::vault_mobile_free(empty) };
        finish_close(ticket, true, false);
    }
}

#[test]
fn ready_after_failure_or_revocation_is_a_noop() {
    for (phase, code) in [
        (FLOW_FLAG_MAILBOX_ERROR, FLOW_CODE_NATIVE),
        (FLOW_FLAG_MAILBOX_REVOKED, FLOW_CODE_CANCELLED),
    ] {
        let mut mailbox = Mailbox::new(1, 2);
        assert!(mailbox.failure(phase, code, 0));
        let revision = mailbox.revision;
        assert!(!mailbox.ready(2, 2));
        assert!(!mailbox.contract_fault);
        assert_eq!(mailbox.revision, revision);
        assert_eq!(mailbox.flags(), phase);
    }
}

#[test]
fn classification_purpose_errors_and_oversized_frames_retire_without_selection() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);

    let (ticket, _) = start(true);
    let rejected = fragment(ticket, &fragments[0]);
    assert_eq!(
        rejected.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.guidance, FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let unsupported = fragment(ticket, &[8, 1, 16, 5][..]);
    assert_eq!(
        unsupported.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::UnsupportedRequest as u32
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let oversized = vec![b'a'; MAX_FRAGMENT_BYTES + 1];
    // SAFETY: The bounded owned vector remains readable for the call.
    let rejected =
        unsafe { crate::vault_flow_fragment(ticket, oversized.as_ptr(), oversized.len()) };
    assert_eq!(
        rejected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::ResourceLimit as u32
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn selection_request_mailbox_revisions_consume_and_retirement() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);

    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_TRANSFERRING);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    assert_eq!(
        crate::vault_flow_consume(ticket, state.revision),
        FLOW_CONSUME_BUSY
    );

    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_eq!(selected.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(state.revision, 1);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_SCANNING
    );
    assert_eq!(state.unique_fragments, 1);
    assert!(state.expected_fragments > 1);

    assert_eq!(crate::vault_flow_consume(ticket, 0), FLOW_CONSUME_ABSENT);
    let progressed = report(ticket, FLOW_REPORT_PROGRESS, 2, state.expected_fragments);
    assert_eq!(progressed.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).revision, 2);
    assert_eq!(
        report(ticket, FLOW_REPORT_PROGRESS, 2, state.expected_fragments).scan_commands(),
        0
    );
    assert_eq!(crate::vault_flow_consume(ticket, 1), FLOW_CONSUME_CHANGED);
    let ready = report(
        ticket,
        FLOW_REPORT_READY,
        state.expected_fragments,
        state.expected_fragments,
    );
    assert_eq!(ready.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 3);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!(crate::vault_flow_consume(ticket, 3), FLOW_CONSUME_CONSUMED);
    assert_eq!(crate::vault_flow_consume(ticket, 3), FLOW_CONSUME_CONSUMED);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_CONSUMED,
        FLOW_FLAG_CONSUMED
    );

    let ack = event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT);
    assert_eq!(ack.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_PASSIVE);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::InvalidHandle
    );

    let retired = event(ticket, LIFECYCLE_UNIFIED_SELECTED_RETIRED, FRONT);
    assert_eq!(retired.status, VaultNativeStatus::Ok);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_RETIRED,
        FLOW_FLAG_MAILBOX_RETIRED
    );

    let cancel = strip_camera(crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    ));
    assert_eq!(
        cancel.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_DRAINED);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_NONE);
}

#[test]
fn selection_ready_event_before_selected_creates_ready_mailbox_once() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    let accepted = fragment(ticket, &single);
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).scan_commands(),
        SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_eq!(adopted.frame_state, 3);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    // Event 64 arrives before UNIFIED_SELECTED: the flow keeps the closed fact
    // and the mailbox becomes ready when UNIFIED_SELECTED installs it.
    let closed = crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_CAPTURE_CLOSED,
        FRONT,
    );
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    let state = snapshot(ticket);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_SCANNING
    );
    assert_eq!(state.revision, 1);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(state.revision, 2);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!((state.unique_fragments, state.expected_fragments), (1, 1));
    end_work(ticket);
}

#[test]
fn selection_ready_event_after_selected_publishes_ready_once() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    let _single = fragment(ticket, &single);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).scan_commands(),
        SCAN_SIGNAL_UNIFIED_CHANGED
    );
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).frame_state,
        3
    );
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(state.revision, 1);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_SCANNING
    );
    // Event 64 arrives after UNIFIED_SELECTED: the mailbox advances once.
    let closed = strip_camera(crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_CAPTURE_CLOSED,
        FRONT,
    ));
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_eq!(
        closed.scan_commands() & SCAN_SIGNAL_UNIFIED_CHANGED,
        SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let state = snapshot(ticket);
    assert_eq!(state.revision, 2);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!((state.unique_fragments, state.expected_fragments), (1, 1));
    // A repeated close fact does not advance the ready mailbox again.
    let repeat = strip_camera(crate::viewing_api::camera::test_camera_event(
        crate::viewing_api::camera::LIFECYCLE_CAMERA_CAPTURE_CLOSED,
        FRONT,
    ));
    assert_eq!(repeat.scan_commands() & SCAN_SIGNAL_UNIFIED_CHANGED, 0);
    assert_eq!(snapshot(ticket).revision, 2);
    end_work(ticket);
}

#[test]
fn malformed_single_part_request_refuses_adoption_and_next_flow_starts() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let faults = crate::vault_work_faults();
    // CRC-valid single shard with an invalid two-byte protobuf body.
    let malformed = &[
        8, 1, 16, 4, 24, 2, 37, 255, 18, 217, 65, 40, 1, 48, 0, 58, 2, 0, 0, 69, 139, 222, 173, 133,
    ][..];
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let scanned = fragment(ticket, malformed);
    assert_eq!(scanned.status, VaultNativeStatus::Ok);
    assert_eq!(
        scanned.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CANDIDATE);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::InvalidInput);
    assert_eq!(adopted.frame_state, 0);
    assert_eq!(
        (adopted.unique_fragments, adopted.expected_fragments),
        (0, 0)
    );
    assert!(adopted.scan.bytes.iter().all(|&byte| byte == 0));
    let failed = event(ticket, LIFECYCLE_UNIFIED_WORK_FAILED, FRONT);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_eq!(
        failed.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
    );
    assert_eq!(crate::vault_work_faults(), faults);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    let cancel = event(
        ticket,
        LIFECYCLE_UNIFIED_CANCEL,
        FRONT | VAULT_FACT_DELIBERATE,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);

    assert_next_request_adopts();
}

fn assert_next_request_adopts() {
    let (next, next_started) = start(false);
    assert_eq!(next_started.status, VaultNativeStatus::Ok);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    let accepted = fragment(next, &single);
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        event(next, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).scan_commands(),
        SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let next_adopted = crate::round_abi::adopt_unified_round_ticket(next);
    assert_eq!(next_adopted.status, VaultNativeStatus::Ok);
    assert_eq!(next_adopted.frame_state, 3);
    assert_eq!(
        (
            next_adopted.unique_fragments,
            next_adopted.expected_fragments
        ),
        (1, 1)
    );
    assert_eq!(
        crate::vault_round_cancel_intake(next_adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(next), VaultNativeStatus::Ok);
}

#[test]
fn selected_ready_event_uses_final_fragment_count() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let state = snapshot(ticket);
    let expected = state.expected_fragments;
    assert!(
        expected > 1,
        "the packed progress must differ from the initial count"
    );
    let handle = "aa".repeat(32);
    let event_json = format!(
        "{{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"scanReady\",\"result\":{{\"handle\":\"{handle}\"}}}}"
    );
    let packed = (u64::from(expected) << 32) | u64::from(expected);
    // SAFETY: The owned string and handle remain readable for this call.
    let applied = strip_camera(unsafe {
        crate::vault_flow_selected_event(
            ticket,
            event_json.as_ptr(),
            event_json.len(),
            handle.as_ptr(),
            handle.len(),
            packed,
        )
    });
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_ne!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let ready = snapshot(ticket);
    assert_eq!(ready.revision, 2);
    assert_eq!(
        ready.flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    assert_eq!(
        (ready.unique_fragments, ready.expected_fragments),
        (expected, expected)
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn selected_event_mailbox_flag_is_a_table_over_phase_and_lifecycle() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let handle = "aa".repeat(32);
    let fresh = || {
        crate::reset_process_owner_for_test();
        let _ = install_viewing();
    };
    let live_mailbox = || -> (u64, u32) {
        fresh();
        let (ticket, started) = start(false);
        assert_eq!(started.status, VaultNativeStatus::Ok);
        let _ = request_candidate(ticket);
        assert_eq!(
            crate::round_abi::adopt_unified_round_ticket(ticket).status,
            VaultNativeStatus::Pending
        );
        assert_eq!(
            event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
            VaultNativeStatus::Ok
        );
        let expected = snapshot(ticket).expected_fragments;
        (ticket, expected)
    };
    let progress_event = |unique: u32, expected: u32| {
        format!(
            "{{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"scanProgress\",\"result\":{{\"uniqueFragments\":{unique},\"expectedFragments\":{expected}}}}}"
        )
    };
    let ready_event = |ready_handle: &str| {
        format!(
            "{{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"scanReady\",\"result\":{{\"handle\":\"{ready_handle}\"}}}}"
        )
    };
    let malformed_progress = "{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"scanProgress\",\"result\":{\"uniqueFragments\":2}}";
    let error_event = "{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"error\",\"result\":{\"code\":\"native\"}}";
    let revoked_event = "{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"revoked\",\"result\":{}}";
    let cleanup_event = "{\"version\":1,\"kind\":\"sharedSpend\",\"id\":\"bb\",\"phase\":\"cleanupDelayed\",\"result\":{}}";

    // scanProgress: live scanning mailbox owns it and advances the revision.
    let (ticket, expected) = live_mailbox();
    let applied = selected_event(ticket, &progress_event(2, expected), &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_ne!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(snapshot(ticket).revision, 2);
    let _ = finish_close(ticket, true, false);

    // A repeated progress count is still owned by the live scanning mailbox.
    let (ticket, expected) = live_mailbox();
    let applied = selected_event(ticket, &progress_event(1, expected), &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.scan_commands(), 0);
    assert_ne!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(snapshot(ticket).revision, 1);
    let _ = finish_close(ticket, true, false);

    // scanReady: live scanning mailbox owns the ready event.
    let (ticket, expected) = live_mailbox();
    let packed = (u64::from(expected) << 32) | u64::from(expected);
    let applied = selected_event(ticket, &ready_event(&handle), &handle, packed);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_ne!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_READY
    );
    // An ignored late scanProgress still belongs to the live ready mailbox.
    let ignored = selected_event(
        ticket,
        &progress_event(expected, expected),
        &handle,
        u64::MAX,
    );
    assert_eq!(ignored.status, VaultNativeStatus::Ok);
    assert_ne!(ignored.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // error: always direct, never mailbox-owned.
    let (ticket, expected) = live_mailbox();
    let applied = selected_event(ticket, error_event, &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_ERROR
    );
    // A progress event after the mailbox entered error is still not owned.
    let after_error = selected_event(ticket, &progress_event(2, expected), &handle, u64::MAX);
    assert_eq!(after_error.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // revoked: always direct, never mailbox-owned.
    let (ticket, expected) = live_mailbox();
    let applied = selected_event(ticket, revoked_event, &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_REVOKED,
        FLOW_FLAG_MAILBOX_REVOKED
    );
    // A progress event after the mailbox was revoked is still not owned.
    let after_revoked = selected_event(ticket, &progress_event(2, expected), &handle, u64::MAX);
    assert_eq!(after_revoked.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // Malformed progress moves the mailbox to error, so the bit stays clear.
    let (ticket, _) = live_mailbox();
    let malformed = selected_event(ticket, malformed_progress, &handle, u64::MAX);
    assert_eq!(malformed.status, VaultNativeStatus::Ok);
    assert_eq!(malformed.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_ERROR
    );
    let _ = finish_close(ticket, true, false);

    // A contract fault also clears the bit for this and later progress.
    let (ticket, expected) = live_mailbox();
    let faulted = selected_event(ticket, &progress_event(0, expected), &handle, u64::MAX);
    assert_eq!(faulted.status, VaultNativeStatus::Internal);
    assert_eq!(faulted.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    assert_eq!(
        snapshot(ticket).flags & FLOW_FLAG_MAILBOX_FAULT,
        FLOW_FLAG_MAILBOX_FAULT
    );
    let after_fault = selected_event(ticket, &progress_event(2, expected), &handle, u64::MAX);
    assert_eq!(after_fault.status, VaultNativeStatus::Internal);
    assert_eq!(after_fault.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // cleanupDelayed: an ignored phase returns status 0 but no mailbox bit.
    let (ticket, _) = live_mailbox();
    let applied = selected_event(ticket, cleanup_event, &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // No selected mailbox yet: unowned and no bit.
    fresh();
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let _ = request_candidate(ticket);
    let applied = selected_event(ticket, &progress_event(2, 9), &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // A scanReady for another handle is ignored and does not get the bit.
    let (ticket, _) = live_mailbox();
    let wrong_handle = "cc".repeat(32);
    let applied = selected_event(ticket, &ready_event(&wrong_handle), &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);

    // A retired mailbox no longer owns progress or ready.
    let (ticket, expected) = live_mailbox();
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED_RETIRED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let applied = selected_event(ticket, &progress_event(2, expected), &handle, u64::MAX);
    assert_eq!(applied.status, VaultNativeStatus::Ok);
    assert_eq!(applied.flags & LIFECYCLE_FLAG_SELECTED_MAILBOX, 0);
    let _ = finish_close(ticket, true, false);
}

#[test]
fn mailbox_failure_is_stable_and_contract_faults_are_flag_reported() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let state = snapshot(ticket);
    let expected = state.expected_fragments;

    let failed = report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 11);
    assert_eq!(failed.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 2);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_ERROR
    );
    assert_eq!(state.guidance, FLOW_CODE_NATIVE);
    assert_eq!(state.refusal, 11);
    assert_eq!(
        report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 11).scan_commands(),
        0
    );
    assert_eq!(snapshot(ticket).revision, state.revision);

    let conflicting = report(ticket, FLOW_REPORT_REVOKED, FLOW_CODE_CANCELLED, 0);
    assert_eq!(conflicting.status, VaultNativeStatus::Ok);
    assert_eq!(conflicting.scan_commands(), 0);
    assert_eq!(snapshot(ticket).flags & FLOW_FLAG_MAILBOX_FAULT, 0);
    assert_eq!(snapshot(ticket).revision, state.revision);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    let _ = expected;
}

#[test]
fn mailbox_rejects_impossible_progress_ready_and_consume_transitions() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let expected = snapshot(ticket).expected_fragments;
    let invalid = report(ticket, FLOW_REPORT_PROGRESS, 0, expected);
    assert_eq!(invalid.status, VaultNativeStatus::Internal);
    let state = snapshot(ticket);
    assert_eq!(state.revision, 1);
    assert_eq!(
        state.flags & FLOW_FLAG_MAILBOX_FAULT,
        FLOW_FLAG_MAILBOX_FAULT
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn adopt_address_transfers_once_and_selection_rejects_wrong_phase() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let address = own_address();
    let (ticket, _) = start(false);
    address_candidate(ticket, &address);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(super::adopt_address(ticket), Ok(()));
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    assert_eq!(snapshot(ticket).kind, UNIFIED_KIND_ADDRESS);
    assert_eq!(
        super::adopt_address(ticket),
        Err(VaultNativeStatus::InvalidHandle)
    );
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_HANDOFF);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_PASSIVE);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn retirement_omits_cover_for_healthy_deliberate_cancel_and_covers_interrupts_and_faults() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();

    let (ticket, _) = start(false);
    let effects = finish_close(ticket, true, false);
    assert_eq!(
        effects,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
    );

    let (ticket, _) = start(false);
    let interrupted = finish_close(ticket, false, true);
    assert_eq!(
        interrupted,
        LIFECYCLE_EFFECT_UNIFIED_COVER
            | LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | SCAN_SIGNAL_UNIFIED_CHANGED
    );

    let (ticket, _) = start(false);
    let cancel = strip_camera(crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    ));
    assert_eq!(cancel.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    let done = strip_camera(crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_EFFECTS_DONE,
        4,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
        ticket,
    ));
    assert_eq!(done.status, VaultNativeStatus::Ok);
    assert_eq!(
        done.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    let state = snapshot(ticket);
    assert_eq!(state.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(state.phase, UNIFIED_PHASE_DRAINED);
    let _ = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancellation_during_transfer_waits_for_selected_outcome() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let address = own_address();
    let (ticket, _) = start(false);
    address_candidate(ticket, &address);
    assert_eq!(super::adopt_address(ticket), Ok(()));
    let pending = event(ticket, LIFECYCLE_UNIFIED_CANCEL, FRONT);
    assert_eq!(pending.scan_commands(), 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(
        selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

fn finish_open_for_fixture(ticket: u64) {
    let cancel = crate::vault_lifecycle_event(
        LIFECYCLE_UNIFIED_CANCEL,
        3,
        FRONT | VAULT_FACT_DELIBERATE,
        ticket,
    );
    assert_eq!(cancel.status, VaultNativeStatus::Ok);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

fn fixture_snapshot(ticket: u64) -> String {
    let state = snapshot(ticket);
    format!(
        "{{\"status\": {}, \"kind\": {}, \"phase\": {}, \"revision\": {}, \"uniqueFragments\": {}, \"expectedFragments\": {}, \"guidance\": {}, \"detectedNetwork\": {}, \"refusal\": {}, \"flags\": {}}}",
        state.status,
        state.kind,
        state.phase,
        state.revision,
        state.unique_fragments,
        state.expected_fragments,
        state.guidance,
        state.detected_network,
        state.refusal,
        state.flags
    )
}

#[test]
fn scan_flow_fixture_matches_rust() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let mut cases = Vec::new();
    let mut case = |name: &str, fragment_text: &[u8], facts: u32| {
        let (ticket, started) = start(facts & VAULT_FACT_ADDRESS_ONLY != 0);
        assert_eq!(started.status, VaultNativeStatus::Ok);
        let scanned = fragment(ticket, fragment_text);
        let state = fixture_snapshot(ticket);
        cases.push(format!(
            "    {{\"name\": \"{name}\", \"fragment\": {fragment_text:?}, \"facts\": {}, \"event\": {{\"status\": {}, \"effects\": {}, \"reply\": {}, \"flags\": {}}}, \"fragmentResult\": {{\"status\": {}, \"effects\": {}, \"reply\": {}, \"flags\": {}}}, \"snapshot\": {state}}}",
            facts | FRONT,
            started.status as u32,
            started.scan_commands(),
            started.reply,
            started.flags,
            scanned.status as u32,
            scanned.scan_commands(),
            scanned.reply,
            scanned.flags
        ));
        if state.contains(&format!("\"phase\": {}", UNIFIED_PHASE_CLOSING)) {
            assert_eq!(
                event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
            assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
        } else {
            finish_open_for_fixture(ticket);
        }
    };
    case("guidance_unsupported", b"unrelated", 0);
    case(
        "guidance_payment_link",
        b"zcash:u1publicfixture?amount=1",
        0,
    );
    let fragments = abi_unified_fragments(80);
    case("request_candidate", &fragments[0], 0);
    case("purpose_rejected", &fragments[0], VAULT_FACT_ADDRESS_ONLY);
    case("unsupported_version", &[8, 2, 16, 4][..], 0);
    case("address_candidate", own_address().as_bytes(), 0);
    let single_part = crate::round_api::intake_tests::abi_unified_single_fragment();
    let expected = format!(
        "{{\n  \"version\": 1,\n  \"singlePartRequest\": {:?},\n  \"events\": {{\"unifiedScanStart\": {}, \"cameraQuiet\": {}, \"cameraClosed\": {}, \"selected\": {}, \"workFailed\": {}, \"selectionSeen\": {}, \"cancel\": {}, \"cancelledHidden\": {}, \"selectedRetired\": {}, \"effectsDone\": {}}},\n  \"effects\": {{\"cameraClose\": {}, \"cameraChanged\": {}, \"cover\": {}, \"retire\": {}, \"changed\": {}}},\n  \"facts\": {{\"foreground\": {}, \"addressOnly\": {}, \"deliberate\": {}}},\n  \"phases\": {{\"scanning\": {}, \"stopping\": {}, \"candidate\": {}, \"handoff\": {}, \"passive\": {}, \"closing\": {}, \"drained\": {}, \"closed\": {}}},\n  \"codes\": {{\"unsupportedQr\": {}, \"paymentLink\": {}, \"scanPurposeRequestNotAllowed\": {}}},\n  \"flags\": {{\"consumed\": {}, \"mailboxScanning\": {}, \"mailboxReady\": {}, \"mailboxError\": {}, \"mailboxRevoked\": {}, \"mailboxRetired\": {}, \"mailboxFault\": {}}},\n  \"cases\": [\n{}\n  ]\n}}\n",
        single_part.as_slice(),
        LIFECYCLE_UNIFIED_SCAN_START,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        LIFECYCLE_UNIFIED_SELECTED,
        LIFECYCLE_UNIFIED_WORK_FAILED,
        LIFECYCLE_UNIFIED_SELECTION_SEEN,
        LIFECYCLE_UNIFIED_CANCEL,
        LIFECYCLE_UNIFIED_CANCELLED_HIDDEN,
        LIFECYCLE_UNIFIED_SELECTED_RETIRED,
        LIFECYCLE_UNIFIED_EFFECTS_DONE,
        crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE,
        crate::viewing_api::camera::SCAN_SIGNAL_CAMERA_CHANGED,
        LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        SCAN_SIGNAL_UNIFIED_CHANGED,
        VAULT_FACT_FOREGROUND,
        VAULT_FACT_ADDRESS_ONLY,
        VAULT_FACT_DELIBERATE,
        UNIFIED_PHASE_SCANNING,
        UNIFIED_PHASE_STOPPING,
        UNIFIED_PHASE_CANDIDATE,
        UNIFIED_PHASE_HANDOFF,
        UNIFIED_PHASE_PASSIVE,
        UNIFIED_PHASE_CLOSING,
        UNIFIED_PHASE_DRAINED,
        UNIFIED_PHASE_CLOSED,
        FLOW_CODE_UNSUPPORTED_QR,
        FLOW_CODE_PAYMENT_LINK,
        FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        FLOW_FLAG_CONSUMED,
        FLOW_FLAG_MAILBOX_SCANNING,
        FLOW_FLAG_MAILBOX_READY,
        FLOW_FLAG_MAILBOX_ERROR,
        FLOW_FLAG_MAILBOX_REVOKED,
        FLOW_FLAG_MAILBOX_RETIRED,
        FLOW_FLAG_MAILBOX_FAULT,
        cases.join(",\n")
    );
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/app/scan_flow_v1.json");
    if std::env::var_os("VAULT_WRITE_ADAPTER_CONTRACTS").is_some() {
        std::fs::write(&path, &expected).unwrap();
    }
    assert_eq!(std::fs::read_to_string(path).unwrap(), expected);
}

#[test]
fn native_failure_report_closes_with_its_local_code_or_storage_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_UNAVAILABLE, 0);
    assert_eq!(
        failed.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_COVER
            | LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.guidance, FLOW_CODE_UNAVAILABLE);
    assert_eq!(state.refusal, 0);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);

    let (ticket, _) = start(false);
    let storage = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_STORAGE, 9);
    assert_eq!(
        storage.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER,
        LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(snapshot(ticket).guidance, FLOW_CODE_STORAGE);
    assert_ne!(crate::vault_work_faults(), 0);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn typed_native_failure_keeps_refusal_without_work_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_NATIVE, 13);
    assert_eq!(failed.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(state.refusal, 13);
    assert_eq!(crate::vault_work_faults(), 0);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn camera_fence_and_close_keep_candidate_without_foreground_facts() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);
    let (ticket, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let scanned = fragment(ticket, &fragments[0]);
    assert_eq!(
        scanned.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let quiet = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(quiet.status, VaultNativeStatus::Ok);
    assert_eq!(quiet.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_REQUEST);
    finish_close(ticket, false, false);

    let address = own_address();
    let (ticket, _) = start(false);
    assert_eq!(
        fragment(ticket, &address).reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let closed = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_CLOSED,
        VAULT_FACT_DEVICE_SAFE,
    );
    assert_eq!(closed.status, VaultNativeStatus::Ok);
    assert_eq!(closed.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_CANDIDATE);
    assert_eq!(state.kind, UNIFIED_KIND_ADDRESS);
    finish_close(ticket, false, false);
}

#[test]
fn paused_camera_refuses_frames_with_paused_reply_and_consumes_nothing() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    assert_eq!(
        crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, 0, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let paused = crate::vault_lifecycle_event(LIFECYCLE_INACTIVE, 1, FRONT, 0);
    assert_eq!(paused.status, VaultNativeStatus::Ok);
    let address = own_address();
    let refused = unsafe { crate::vault_flow_fragment(ticket, address.as_ptr(), address.len()) };
    assert_eq!(refused.status, VaultNativeStatus::Ok);
    assert_eq!(
        refused.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_PAUSED
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_SCANNING);
    assert_eq!(state.kind, UNIFIED_KIND_NONE);
    assert_eq!(state.guidance, FLOW_CODE_NONE);
    let resumed = crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, 2, FRONT, 0);
    assert_eq!(resumed.status, VaultNativeStatus::Ok);
    let accepted = strip_camera(unsafe {
        crate::vault_flow_fragment(ticket, address.as_ptr(), address.len())
    });
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let state = snapshot(ticket);
    assert_eq!(state.phase, UNIFIED_PHASE_STOPPING);
    assert_eq!(state.kind, UNIFIED_KIND_ADDRESS);
    finish_close(ticket, true, false);
}

#[test]
fn locked_unified_camera_refuses_frames_and_keeps_scanning_until_closed() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let fragments = abi_unified_fragments(80);
    let accepted = fragment(ticket, &fragments[0]);
    assert_eq!(
        accepted.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let locked = crate::vault_lifecycle_event(LIFECYCLE_LOCK_NOW, 1, FRONT, 0);
    assert_ne!(
        locked.scan_commands() & crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0
    );
    let refused =
        unsafe { crate::vault_flow_fragment(ticket, fragments[0].as_ptr(), fragments[0].len()) };
    assert_eq!(refused.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(
        refused.reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED
    );
    assert!(snapshot(ticket).phase >= UNIFIED_PHASE_CLOSING);
}

#[test]
fn camera_fence_cleanup_fault_closes_with_one_terminal_failure() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let fragments = abi_unified_fragments(80);
    let (ticket, _) = start(false);
    assert_eq!(
        fragment(ticket, &fragments[0]).reply,
        crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    let quiet = event(
        ticket,
        LIFECYCLE_UNIFIED_CAMERA_QUIET,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_eq!(quiet.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    let notice = crate::vault_flow_notice(ticket);
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(
        std::str::from_utf8(text)
            .unwrap()
            .contains("\"phase\":\"error\"")
    );
    unsafe { crate::vault_mobile_free(notice) };
    finish_close(ticket, false, false);
}

#[test]
fn round_adoption_after_retirement_is_pending_without_storage_fault() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();
    let (ticket, _) = start(false);
    request_candidate(ticket);
    let retired = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        5,
        VAULT_FACT_DEVICE_SAFE,
        30,
    );
    assert_eq!(
        retired.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    let adopted = crate::vault_unified_scan_adopt_round(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    assert_eq!(crate::vault_work_faults(), 0);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancelled_hidden_open_scan_is_refused() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.status, VaultNativeStatus::Pending);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_SCANNING);
    finish_close(ticket, false, false);
}

#[test]
fn cancelled_flow_failure_is_not_an_error_event() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_CANCELLED, 0);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    let notice = crate::vault_flow_notice(ticket);
    // SAFETY: The buffer is released once below.
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(!std::str::from_utf8(text).unwrap().contains("error"));
    // SAFETY: The pointer came from this library and is released once here.
    unsafe { crate::vault_mobile_free(notice) };
    finish_close(ticket, false, false);
}

#[test]
fn unsupported_protocol_version_is_refused_in_both_scan_modes() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    for address_only in [false, true] {
        let (ticket, _) = start(address_only);
        let unsupported = fragment(ticket, &[8, 2, 16, 4][..]);
        assert_eq!(
            unsupported.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
            LIFECYCLE_EFFECT_UNIFIED_RETIRE
        );
        assert_eq!(
            snapshot(ticket).refusal,
            VaultNativeStatus::UnsupportedVersion as u32
        );
        assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    }
    let (ticket, _) = start(false);
    let unknown = fragment(ticket, &[8, 1, 16, 127][..]);
    assert_eq!(
        unknown.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::UnsupportedVersion as u32
    );
    let notice = crate::vault_flow_notice(ticket);
    // SAFETY: The buffer is released once below.
    let text = unsafe { std::slice::from_raw_parts(notice.data, notice.len) };
    assert!(
        std::str::from_utf8(text)
            .unwrap()
            .contains("unsupported_version")
    );
    // SAFETY: The pointer came from this library and is released once here.
    unsafe { crate::vault_mobile_free(notice) };
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn consumed_ready_state_ignores_later_mailbox_failure() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    assert_eq!(
        crate::round_abi::adopt_unified_round_ticket(ticket).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let expected = snapshot(ticket).expected_fragments;
    assert_eq!(
        report(ticket, FLOW_REPORT_READY, expected, expected).scan_commands(),
        SCAN_SIGNAL_UNIFIED_CHANGED
    );
    let ready = snapshot(ticket);
    assert_eq!(
        crate::vault_flow_consume(ticket, ready.revision),
        FLOW_CONSUME_CONSUMED
    );
    let failed = report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_CANCELLED, 0);
    assert_eq!(failed.status, VaultNativeStatus::Ok);
    assert_eq!(failed.scan_commands(), 0);
    let after = snapshot(ticket);
    assert_eq!(after.flags & FLOW_FLAG_MAILBOX_FAULT, 0);
    assert_eq!(after.revision, ready.revision);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn cancelled_during_adoption_accepts_hidden_and_allows_fresh_scan() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let pending = event(
        ticket,
        LIFECYCLE_UNIFIED_CANCEL,
        FRONT | VAULT_FACT_DELIBERATE,
    );
    assert_eq!(pending.scan_commands(), 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, FRONT);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(
        selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    let (next, started) = start(false);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    finish_close(next, true, false);
}

#[test]
fn background_retirement_closes_an_open_scan_and_drops_the_neutral_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    // Leave foreground facts off: the lifecycle event retires the work ticket.
    let retired = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        5,
        VAULT_FACT_DEVICE_SAFE,
        30,
    );
    assert_eq!(
        retired.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    // The neutral owner was released so a later start is not blocked.
    let session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .unwrap();
    assert!(matches!(session.state, SessionState::Idle));
    drop(session);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
}

#[test]
fn credential_result_carries_pending_unified_and_camera_effects() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    let started = crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_SCAN_START, 1, FRONT, ticket);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    let reserved = crate::vault_camera_reserve(ticket, 7, 0, FRONT);
    assert_eq!(reserved.status, VaultNativeStatus::Ok);
    assert_ne!(reserved.ticket, 0);
    {
        let mut owner = crate::viewing_api::healthy_lock().unwrap();
        super::undelivered(&mut owner);
    }
    super::close_camera_after_follow_for_test();
    let credential = crate::vault_credential_cancel(
        0xdead,
        crate::viewing_api::VAULT_CREDENTIAL_REASON_USER,
        10,
    );
    assert_eq!(credential.status, VaultNativeStatus::Ok);
    assert_ne!(
        credential.scan_commands() & SCAN_SIGNAL_UNIFIED_CHANGED,
        0,
        "camera and credential entries must publish a pending unified change"
    );
    assert_ne!(
        credential.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        0
    );
    assert_ne!(
        credential.scan_commands()
            & crate::viewing_api::address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE,
        0,
        "camera follow runs last and adds its pending close effect"
    );
}

fn refusal_frames(wrong_network: bool, size: usize) -> Vec<zeroize::Zeroizing<Vec<u8>>> {
    use vizor_vault_core::NetworkId;
    let network = match (wrong_network, selected_network()) {
        (true, NetworkId::Mainnet) => NetworkId::Testnet,
        (true, NetworkId::Testnet) => NetworkId::Mainnet,
        (_, network) => network,
    };
    crate::round_api::intake_tests::unified_request_frames(
        network,
        vizor_vault_protocol::AccountCommitment::new([0x55; 32]),
        size,
    )
}

fn adopt_first(ticket: u64, first: &[u8]) -> VaultNativeStatus {
    use crate::viewing_api::camera;
    assert_eq!(
        fragment(ticket, first).reply,
        camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        camera::test_camera_event(camera::LIFECYCLE_CAMERA_FENCED, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).status,
        VaultNativeStatus::Ok
    );
    crate::round_abi::adopt_unified_round_ticket(ticket).status
}

#[test]
fn single_part_network_and_account_refusals_preserve_retry_without_cover() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    for (wrong_network, status) in [
        (true, VaultNativeStatus::NetworkMismatch),
        (false, VaultNativeStatus::BindingMismatch),
    ] {
        let frames = refusal_frames(wrong_network, vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES);
        assert_eq!(frames.len(), 1);
        let (ticket, _) = start(false);
        assert_eq!(adopt_first(ticket, &frames[0]), status);
        let refused = event(ticket, LIFECYCLE_UNIFIED_WORK_FAILED, FRONT);
        assert_eq!(
            refused.scan_commands(),
            LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
        );
        for late in [LIFECYCLE_UNIFIED_WORK_FAILED, LIFECYCLE_UNIFIED_CANCEL] {
            assert_eq!(event(ticket, late, FRONT).scan_commands(), 0);
            assert_eq!(snapshot(ticket).refusal, status as u32);
        }
        assert_eq!(finish_close(ticket, false, false), 0);
        assert_eq!(crate::vault_work_faults(), 0);
    }
    assert_next_request_adopts();
}

#[test]
fn multipart_account_refusal_is_a_typed_camera_error() {
    use crate::viewing_api::camera;
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let frames = refusal_frames(false, 80);
    assert!(frames.len() > 1);
    let (ticket, _) = start(false);
    assert_eq!(adopt_first(ticket, &frames[0]), VaultNativeStatus::Pending);
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        camera::test_camera_event(camera::LIFECYCLE_CAMERA_REBOUND, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::Ok
    );
    let slot = crate::vault_camera_snapshot(0);
    for (i, frame) in frames.iter().enumerate().skip(1) {
        let result = crate::vault_camera_frame(
            slot.ticket,
            slot.consumer_epoch,
            frame.as_ptr(),
            frame.len(),
        );
        assert_eq!(result.effects & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
        if i + 1 == frames.len() {
            assert_eq!(result.outcome, camera::VAULT_CAMERA_FRAME_ERROR);
            assert_eq!(
                result.error_status,
                VaultNativeStatus::BindingMismatch as u32
            );
        } else {
            assert_eq!(result.outcome, camera::VAULT_CAMERA_FRAME_PROGRESS);
        }
        assert_eq!(
            crate::vault_camera_frame_delivered(
                slot.ticket,
                result.claim,
                camera::VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
            ),
            0
        );
    }
    // The selected owner publishes the terminal error before retiring its
    // presentation. The mailbox must preserve it even after a late cancel.
    let status = VaultNativeStatus::BindingMismatch as u32;
    let published = report(ticket, FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, status);
    assert_eq!(published.scan_commands(), SCAN_SIGNAL_UNIFIED_CHANGED);
    assert_eq!(snapshot(ticket).refusal, status);
    let refusal = report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_NATIVE, status);
    assert_eq!(
        refusal.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
    );
    assert_eq!(snapshot(ticket).refusal, status);
    assert_eq!(finish_close(ticket, false, false), 0);
    assert_eq!(crate::vault_work_faults(), 0);
}

#[test]
fn cleanup_failure_overrides_a_refusal_even_after_retire() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_NATIVE, 3);
    let fault = event(
        ticket,
        LIFECYCLE_UNIFIED_WORK_FAILED,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_ne!(fault.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    assert_ne!(crate::vault_work_faults(), 0);
    finish_close(ticket, true, false);
    crate::viewing_api::private_work::reset_for_test();
}

#[test]
fn hidden_ack_fault_during_refusal_is_ticket_bound_and_still_closes() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let (ticket, _) = start(false);
    report(ticket, FLOW_REPORT_FLOW_FAILURE, FLOW_CODE_NATIVE, 11);
    event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    let facts = FRONT | VAULT_FACT_CLEANUP_FAULT;
    let stale = event(ticket + 1, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, facts);
    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(crate::vault_work_faults(), 0);
    let hidden = event(ticket, LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, facts);
    assert_ne!(hidden.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(snapshot(ticket).guidance, FLOW_CODE_STORAGE);
    assert_ne!(crate::vault_work_faults(), 0);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    crate::viewing_api::private_work::reset_for_test();
}

#[test]
fn cleanup_fault_wins_over_simultaneous_adoption_refusal() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let frames = refusal_frames(false, vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES);
    let (ticket, _) = start(false);
    assert_eq!(
        adopt_first(ticket, &frames[0]),
        VaultNativeStatus::BindingMismatch
    );
    let fault = event(
        ticket,
        LIFECYCLE_UNIFIED_WORK_FAILED,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_eq!(
        fault.scan_commands(),
        LIFECYCLE_EFFECT_UNIFIED_RETIRE
            | SCAN_SIGNAL_UNIFIED_CHANGED
            | LIFECYCLE_EFFECT_UNIFIED_COVER
    );
    assert_eq!(snapshot(ticket).refusal, VaultNativeStatus::Internal as u32);
    assert_ne!(crate::vault_work_faults(), 0);
    finish_close(ticket, false, false);
    crate::viewing_api::private_work::reset_for_test();
}

fn retire_scan_work() {
    healthy_lock()
        .unwrap()
        .lifecycle
        .private_work
        .retire_all(crate::viewing_api::private_work::VAULT_WORK_RETIRE_LOCK);
}

#[test]
fn only_live_typed_or_purpose_refusals_skip_the_cover() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let binding = VaultNativeStatus::BindingMismatch as u32;
    for (code, status, retired, protect) in [
        (FLOW_CODE_NATIVE, 0, false, true),
        (FLOW_CODE_EXPIRED, 0, false, true),
        (FLOW_CODE_CANCELLED, 0, false, true),
        (FLOW_CODE_NATIVE, binding, false, false),
        (FLOW_CODE_NATIVE, binding, true, true),
        (FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED, 0, false, false),
        (FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED, 0, true, true),
    ] {
        let (ticket, _) = start(false);
        if retired {
            retire_scan_work();
        }
        let failed = report(ticket, FLOW_REPORT_FLOW_FAILURE, code, status);
        assert_eq!(
            failed.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER != 0,
            protect,
            "code={code} status={status} retired={retired}"
        );
        assert_eq!(snapshot(ticket).refusal, status);
        assert_eq!(snapshot(ticket).guidance, code);
        finish_close(ticket, false, false);
        assert_eq!(crate::vault_work_faults(), 0);
    }
}

#[test]
fn operational_adoption_failures_cover_even_in_foreground() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    for status in [
        VaultNativeStatus::ViewingStale,
        VaultNativeStatus::Unavailable,
        VaultNativeStatus::ViewingUnavailable,
    ] {
        let (ticket, _) = start(false);
        request_candidate(ticket);
        drop(begin_round_adopt(ticket).unwrap());
        round_adopt_failed(ticket, status);
        let failed = event(ticket, LIFECYCLE_UNIFIED_WORK_FAILED, FRONT);
        assert_ne!(failed.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
        assert_eq!(snapshot(ticket).refusal, status as u32);
        finish_close(ticket, false, false);
        assert_eq!(crate::vault_work_faults(), 0);
    }
}

#[test]
fn deliberate_cancel_requires_live_foreground_at_cancel_and_transfer_completion() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let address = own_address();
    for (transfer, cancel_facts, selected_facts, retire, protect) in [
        (false, 0, FRONT, false, true),
        (false, FRONT, FRONT, true, true),
        (true, FRONT, FRONT, false, false),
        (true, 0, FRONT, false, true),
        (true, FRONT, 0, false, true),
        (true, FRONT, FRONT, true, true),
    ] {
        let (ticket, _) = start(false);
        if transfer {
            address_candidate(ticket, &address);
            adopt_address(ticket).unwrap();
        }
        if retire && !transfer {
            retire_scan_work();
        }
        let cancel = event(
            ticket,
            LIFECYCLE_UNIFIED_CANCEL,
            cancel_facts | VAULT_FACT_DELIBERATE,
        );
        let close = if transfer {
            assert_eq!(cancel.scan_commands(), 0);
            if retire {
                retire_scan_work();
            }
            event(ticket, LIFECYCLE_UNIFIED_SELECTED, selected_facts)
        } else {
            cancel
        };
        assert_ne!(close.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE, 0);
        assert_eq!(
            close.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER != 0,
            protect
        );
        finish_close(ticket, false, false);
    }
}

#[test]
fn binary_frame_version_kind_and_purpose_refusals_skip_cover_and_work_faults() {
    use crate::viewing_api::camera;
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();

    let request_frame = refusal_frames(false, vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES)
        .into_iter()
        .next()
        .unwrap();
    let cases: &[(&[u8], bool, VaultNativeStatus, u32)] = &[
        (
            &[8, 2, 16, 4],
            false,
            VaultNativeStatus::UnsupportedVersion,
            FLOW_CODE_NONE,
        ),
        (
            &[8, 1, 16, 1, 24, 1],
            false,
            VaultNativeStatus::UnsupportedRequest,
            FLOW_CODE_NONE,
        ),
        (
            &[8, 1, 16, 5, 24, 1],
            false,
            VaultNativeStatus::UnsupportedRequest,
            FLOW_CODE_NONE,
        ),
        (
            request_frame.as_slice(),
            true,
            VaultNativeStatus::Ok,
            FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        ),
    ];

    for &(frame, address_only, expected_refusal, expected_guidance) in cases {
        let (ticket, _) = start(address_only);
        let result = fragment(ticket, frame);
        assert_eq!(result.reply, camera::VAULT_CAMERA_FRAME_TERMINAL);
        assert_eq!(
            result.scan_commands(),
            LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED
        );
        let snap = snapshot(ticket);
        assert_eq!(snap.phase, UNIFIED_PHASE_CLOSING);
        assert_eq!(snap.refusal, expected_refusal as u32);
        assert_eq!(snap.guidance, expected_guidance);
        assert_eq!(finish_close(ticket, false, false), 0);
        assert_eq!(crate::vault_work_faults(), 0);
    }
    assert_next_request_adopts();
}

fn selected_read_json(ticket: u64, id: &str, handle: &str) -> serde_json::Value {
    // SAFETY: The borrowed UTF-8 slices remain readable for this call, and the
    // returned buffer is freed once immediately after copying its bytes.
    let buffer = unsafe {
        crate::vault_flow_selected_read(
            ticket,
            id.as_ptr(),
            id.len(),
            handle.as_ptr(),
            handle.len(),
        )
    };
    // SAFETY: `buffer` was allocated by `vault_flow_selected_read` in this library.
    let text = unsafe { std::slice::from_raw_parts(buffer.data, buffer.len) };
    let parsed: serde_json::Value = serde_json::from_slice(text).unwrap();
    // SAFETY: `buffer` is freed once here.
    unsafe { crate::vault_mobile_free(buffer) };
    parsed
}

#[test]
fn open_flow_fault_close_and_closing_states_fail_selected_mailbox_closed() {
    use crate::viewing_api::camera;
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    let id = "11".repeat(32);
    let handle = "22".repeat(32);

    // 1. Single-part READY mailbox in open HANDOFF followed by open-flow storage fault.
    let (ticket, _) = start(false);
    let single = crate::round_api::intake_tests::abi_unified_single_fragment();
    assert_eq!(
        fragment(ticket, &single).reply,
        camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).status,
        VaultNativeStatus::Ok
    );
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_eq!(
        camera::test_camera_event(camera::LIFECYCLE_CAMERA_CAPTURE_CLOSED, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let ready_before = snapshot(ticket);
    assert_eq!(ready_before.phase, UNIFIED_PHASE_HANDOFF);
    assert_ne!(ready_before.flags & FLOW_FLAG_MAILBOX_READY, 0);
    assert_eq!(
        selected_read_json(ticket, &id, &handle)["phase"],
        serde_json::json!("scanReady")
    );

    let faulted = report(
        ticket,
        FLOW_REPORT_FLOW_FAILURE,
        FLOW_CODE_STORAGE,
        VaultNativeStatus::Internal as u32,
    );
    assert_ne!(faulted.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_ne!(faulted.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE, 0);
    let after = snapshot(ticket);
    assert_eq!(after.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(after.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(after.guidance, FLOW_CODE_STORAGE);
    assert_ne!(after.flags & FLOW_FLAG_MAILBOX_ERROR, 0);
    assert!(after.revision > ready_before.revision);

    let read = selected_read_json(ticket, &id, &handle);
    assert_eq!(read["status"], serde_json::json!("snapshot"));
    assert_eq!(read["phase"], serde_json::json!("error"));
    assert_eq!(read["code"], serde_json::json!("storage"));
    assert_eq!(read["consumed"], serde_json::json!(false));
    assert!(read.get("progress").is_none());
    assert!(read.get("nativeStatus").is_none());
    assert_eq!(
        crate::vault_flow_consume(ticket, ready_before.revision),
        FLOW_CONSUME_CHANGED
    );
    assert_eq!(
        crate::vault_flow_consume(ticket, after.revision),
        FLOW_CONSUME_ABSENT
    );
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    crate::viewing_api::private_work::reset_for_test();

    // 2. Multi-part SCANNING mailbox in open TRANSFERRING followed by cleanup fault.
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let scanning_before = snapshot(ticket);
    assert_eq!(scanning_before.phase, UNIFIED_PHASE_TRANSFERRING);
    assert_ne!(scanning_before.flags & FLOW_FLAG_MAILBOX_SCANNING, 0);

    let faulted = event(
        ticket,
        LIFECYCLE_UNIFIED_WORK_FAILED,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_ne!(faulted.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    let after = snapshot(ticket);
    assert_eq!(after.phase, UNIFIED_PHASE_CLOSING);
    assert_ne!(after.flags & FLOW_FLAG_MAILBOX_ERROR, 0);
    assert!(after.revision > scanning_before.revision);
    let read = selected_read_json(ticket, &id, &handle);
    assert_eq!(read["phase"], serde_json::json!("error"));
    assert_eq!(read["code"], serde_json::json!("storage"));
    assert_eq!(read["consumed"], serde_json::json!(false));
    assert_eq!(
        crate::vault_flow_consume(ticket, scanning_before.revision),
        FLOW_CONSUME_CHANGED
    );
    assert_eq!(
        crate::vault_flow_consume(ticket, after.revision),
        FLOW_CONSUME_ABSENT
    );
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    crate::viewing_api::private_work::reset_for_test();

    // 3. Already-consumed READY mailbox still fails closed on later storage fault,
    //    and non-fault closing never leaves READY consumable or readable as scanReady.
    let (ticket, _) = start(false);
    assert_eq!(
        fragment(ticket, &single).reply,
        camera::VAULT_CAMERA_FRAME_TERMINAL
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_CAMERA_QUIET, FRONT).status,
        VaultNativeStatus::Ok
    );
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Ok);
    assert_eq!(
        camera::test_camera_event(camera::LIFECYCLE_CAMERA_CAPTURE_CLOSED, FRONT).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
        VaultNativeStatus::Ok
    );
    let rev = snapshot(ticket).revision;
    assert_eq!(
        event(
            ticket,
            LIFECYCLE_UNIFIED_CANCEL,
            FRONT | VAULT_FACT_DELIBERATE
        )
        .status,
        VaultNativeStatus::Ok
    );
    let closing_read = selected_read_json(ticket, &id, &handle);
    assert_eq!(closing_read["phase"], serde_json::json!("revoked"));
    assert_eq!(closing_read["code"], serde_json::json!("cancelled"));
    assert_eq!(crate::vault_flow_consume(ticket, rev), FLOW_CONSUME_ABSENT);
    report(
        ticket,
        FLOW_REPORT_FLOW_FAILURE,
        FLOW_CODE_STORAGE,
        VaultNativeStatus::Internal as u32,
    );
    let storage_read = selected_read_json(ticket, &id, &handle);
    assert_eq!(storage_read["phase"], serde_json::json!("error"));
    assert_eq!(storage_read["code"], serde_json::json!("storage"));
    assert_eq!(storage_read["consumed"], serde_json::json!(false));
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);
    crate::viewing_api::private_work::reset_for_test();
}

#[test]
fn cancelled_hidden_cleanup_fault_during_transfer_pending_cancel_latches_fault_and_covers() {
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();

    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);

    let pending = event(
        ticket,
        LIFECYCLE_UNIFIED_CANCEL,
        FRONT | VAULT_FACT_DELIBERATE,
    );
    assert_eq!(pending.scan_commands(), 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);

    // Foreign/stale ticket carrying cleanup fault does not mutate the live flow.
    let stale = event(
        ticket + 1,
        LIFECYCLE_UNIFIED_CANCELLED_HIDDEN,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(crate::vault_work_faults(), 0);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);

    // Exact ticket hidden ACK carrying cleanup fault escalates open pending-cancel flow.
    let hidden = event(
        ticket,
        LIFECYCLE_UNIFIED_CANCELLED_HIDDEN,
        FRONT | VAULT_FACT_CLEANUP_FAULT,
    );
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    assert_ne!(hidden.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_ne!(hidden.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE, 0);
    assert_ne!(crate::vault_work_faults(), 0);
    let mid = snapshot(ticket);
    assert_eq!(mid.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(mid.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(mid.guidance, FLOW_CODE_STORAGE);

    // Later SELECTED without a repeated cleanup-fault fact cannot downgrade to clean Cancelled.
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    let after_selected = snapshot(ticket);
    assert_eq!(after_selected.phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(after_selected.refusal, VaultNativeStatus::Internal as u32);
    assert_eq!(after_selected.guidance, FLOW_CODE_STORAGE);

    let done = event(ticket, LIFECYCLE_UNIFIED_EFFECTS_DONE, FRONT);
    assert_eq!(done.status, VaultNativeStatus::Ok);
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSED);
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    assert_eq!(end_work(ticket), VaultNativeStatus::Ok);

    // Subsequent unified scan admission is refused while the cleanup fault remains latched.
    assert_eq!(crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN), 0);
    crate::viewing_api::private_work::reset_for_test();
}

#[test]
fn selected_and_selection_seen_require_live_ticket_and_foreground() {
    use crate::viewing_api::{lifecycle::*, private_work::VAULT_WORK_PHASE_PRIVATE};
    let _guard = crate::global_c_abi_test_guard();
    let _payload = install_viewing();
    crate::viewing_api::private_work::reset_for_test();

    // 1. Normal UNIFIED_SELECTED (no pending cancel) with a retired ticket closes Protect + COVER.
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    assert_eq!(
        crate::vault_lifecycle_event(LIFECYCLE_INACTIVE, 10, VAULT_FACT_DEVICE_SAFE, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_work_phase(ticket, VAULT_WORK_PHASE_PRIVATE),
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_TRANSFERRING);

    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_ne!(selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_ne!(
        selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        0
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(
        snapshot(ticket).refusal,
        VaultNativeStatus::ViewingStale as u32
    );
    assert_eq!(
        event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, FRONT).status,
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    finish_close(ticket, false, false);
    assert_eq!(
        crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, 11, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(crate::vault_work_faults(), 0);

    // 2. Normal UNIFIED_SELECTED without VAULT_FACT_FOREGROUND closes Protect + COVER.
    let (ticket, _) = start(false);
    let _first = request_candidate(ticket);
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    assert_eq!(adopted.status, VaultNativeStatus::Pending);
    let selected = event(ticket, LIFECYCLE_UNIFIED_SELECTED, VAULT_FACT_DEVICE_SAFE);
    assert_eq!(selected.status, VaultNativeStatus::Ok);
    assert_ne!(selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
    assert_ne!(
        selected.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE,
        0
    );
    assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
    assert_eq!(
        crate::vault_round_cancel_intake(adopted.scan),
        VaultNativeStatus::Ok
    );
    finish_close(ticket, false, false);
    assert_eq!(crate::vault_work_faults(), 0);

    // 3. SELECTION_SEEN in HANDOFF rejects retired ticket and missing foreground with Protect + COVER.
    for retire_ticket in [true, false] {
        let (ticket, _) = start(false);
        let _first = request_candidate(ticket);
        let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
        assert_eq!(adopted.status, VaultNativeStatus::Pending);
        assert_eq!(
            event(ticket, LIFECYCLE_UNIFIED_SELECTED, FRONT).status,
            VaultNativeStatus::Ok
        );
        assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_HANDOFF);
        let seen_facts = if retire_ticket {
            assert_eq!(
                crate::vault_lifecycle_event(LIFECYCLE_INACTIVE, 12, VAULT_FACT_DEVICE_SAFE, 0)
                    .status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_work_phase(ticket, VAULT_WORK_PHASE_PRIVATE),
                VaultNativeStatus::ViewingStale
            );
            FRONT
        } else {
            VAULT_FACT_DEVICE_SAFE
        };
        let seen = event(ticket, LIFECYCLE_UNIFIED_SELECTION_SEEN, seen_facts);
        assert_eq!(seen.status, VaultNativeStatus::ViewingStale);
        assert_ne!(seen.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_COVER, 0);
        assert_ne!(seen.scan_commands() & LIFECYCLE_EFFECT_UNIFIED_RETIRE, 0);
        assert_eq!(snapshot(ticket).phase, UNIFIED_PHASE_CLOSING);
        assert_eq!(
            crate::vault_round_cancel_intake(adopted.scan),
            VaultNativeStatus::Ok
        );
        finish_close(ticket, false, false);
        if retire_ticket {
            assert_eq!(
                crate::vault_lifecycle_event(LIFECYCLE_ACTIVE, 13, FRONT, 0).status,
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(crate::vault_work_faults(), 0);
    }
}
