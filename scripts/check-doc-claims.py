#!/usr/bin/env python3
"""Check selected normative statements against their source owners, offline."""
if not __debug__:
    raise SystemExit("Optimized Python is forbidden for this verifier")

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
ARCH = "docs/ARCHITECTURE.md"
SECURITY = "docs/SECURITY.md"
PROTOCOL = "crates/vizor-vault-protocol/PROTOCOL.md"
FIXTURES = "fixtures/README.md"
PARITY = "docs/WALLET_PARITY.md"
BODY = "crates/vizor-vault-protocol/src/protobuf/body.rs"
PQ = "crates/vizor-vault-protocol/src/pq_keys.rs"
PROTOCOL_LIB = "crates/vizor-vault-protocol/src/lib.rs"
FRAME = "crates/vizor-vault-protocol/src/frame.rs"
EXPORT = "crates/vizor-vault-core/src/bonsai/keys.rs"
REVEAL = "crates/vizor-vault-mobile/src/viewing_api/reveal_flow.rs"
STORE = "crates/vizor-vault-store/src/multi_wallet/mod.rs"
SPEND = "crates/vizor-vault-core/src/spend.rs"
SPEND_POOLS = "crates/vizor-vault-core/src/spend/pools.rs"
ANDROID = "app/android/app/src/main/kotlin/com/keplr/vizor/vault/AndroidWalletSession.kt"
IOS = "app/ios/Runner/VaultStore.swift"
ADMISSION = "app/lib/core/native/credential_admission_failure.dart"
REFUSALS = "app/lib/core/native/generated/vault_native_status.dart"
ROUND = "app/lib/core/review/native_signing_round_review.dart"
REVIEW = "app/lib/core/review/spend_review.dart"


def read(root, path):
    text = (root / path).read_text(encoding="utf-8")
    if path.endswith(".md"):
        return re.sub(r"<!--.*?-->", "", text, flags=re.S)
    # Keep single-quoted Dart allowlist members. Mask comments and quoted
    # messages so an example in a diagnostic cannot stand in for a call.
    ignored = r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"'
    if path in (REVIEW, ROUND):
        ignored += r"|'(?:\\.|[^'\\\n])*'"
    return re.sub(ignored, " ", text, flags=re.S)


def one(text, pattern, path):
    matches = list(re.finditer(pattern, text, re.M))
    if len(matches) != 1:
        raise ValueError(f"{path}: expected one match for {pattern!r}, found {len(matches)}")
    return matches[0]


def require(text, path, *phrases):
    normalized = " ".join(text.split())
    for phrase in phrases:
        if phrase not in normalized:
            raise ValueError(f"{path}: missing required statement or expression {phrase!r}")


def block(source, path, declaration):
    # Restrict call sites to the named declaration, ending at its own indent.
    start = one(source, r"^( *)" + re.escape(declaration), path)
    end = re.search(r"^" + start[1] + r"\} *$", source[start.end():], re.M)
    if not end:
        raise ValueError(f"{path}: missing closing brace for {declaration}")
    return source[start.start():start.end() + end.end()]


def constant(source, path, name, expected):
    match = one(source, rf"^pub const {name}:\s*\w+\s*=\s*([^;]+);", path)
    if match[1].strip() != expected:
        raise ValueError(f"{path}: {name} must equal {expected}")


def transport(root):
    pq, protocol_lib = read(root, PQ), read(root, PROTOCOL_LIB)
    constant(pq, PQ, "ACCOUNT_QR_PQ_KEYS", "1")
    constant(pq, PQ, "MAX_PQ_KEYS", "10")
    for path in (ARCH, PROTOCOL):
        doc = read(root, path)
        for name, value in (("ACCOUNT_QR_PQ_KEYS", "1"), ("MAX_PQ_KEYS", "10")):
            if one(doc, rf"`{name}\s*=\s*(\d+)`", path)[1] != value:
                raise ValueError(f"{path}: incorrect {name}")
    # One exported key means that no rescan can supply more of them.
    parity = read(root, PARITY)
    require(parity, PARITY, "The account QR carries Quantum-Safe key 0 only. Rescanning it adds that key to an "
            "account connected without it, never further keys")
    if re.search(r"keys run out", parity, re.I):
        raise ValueError(f"{PARITY}: rescanning the account QR cannot replace used Quantum-Safe keys")
    require(read(root, EXPORT), EXPORT, "let end = PqKeyIndex::new(u32::from(ACCOUNT_QR_PQ_KEYS))",
            ".public_keys(PqKeyIndex::ZERO..end)?")
    require(read(root, BODY), BODY, "let entries = r.repeated(4, MAX_PQ_KEYS)?;")
    constant(protocol_lib, PROTOCOL_LIB, "DEFAULT_FRAGMENT_DATA_BYTES", "800")
    constant(protocol_lib, PROTOCOL_LIB, "MAX_FRAGMENT_DATA_BYTES", "1536")
    require(read(root, PROTOCOL), PROTOCOL,
            "The default request target is 800 bytes per QR.", "The hard frame payload cap is 1536 bytes.")
    frame = read(root, FRAME)
    require(block(frame, FRAME, "fn build("), FRAME, "Self::build_with(")
    require(block(frame, FRAME, "fn build_with("), FRAME,
            "if !(2..=MAX_FRAGMENT_DATA_BYTES).contains(&piece) { return Err(Error::FragmentDataLimit(piece)); }")
    require(block(frame, FRAME, "fn parse("), FRAME, "bytes == 0 || bytes > MAX_FRAGMENT_DATA_BYTES")
    reveal = read(root, REVEAL)
    constant(reveal, REVEAL, "ACCOUNT_REVEAL_MAX_BYTES", "vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES")
    constant(reveal, REVEAL, "DISPLAY_REVEAL_MAX_BYTES", "96 * 1024")
    require(block(reveal, REVEAL, "fn max_bytes("), REVEAL,
            "if self.intent == VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL { ACCOUNT_REVEAL_MAX_BYTES } "
            "else { DISPLAY_REVEAL_MAX_BYTES }")
    require(read(root, SECURITY), SECURITY,
            "The ordinary payload limit is 1,536 bytes and the quantum account limit is 96 KiB.")


def credentials(root):
    require(read(root, SECURITY), SECURITY,
            "One Argon2id call uses 65,536 KiB, three iterations and one lane")
    source = read(root, STORE)
    constant(source, STORE, "ARGON_MEMORY_KIB", "65_536")
    constant(source, STORE, "ARGON_ITERATIONS", "3")
    constant(source, STORE, "ARGON_LANES", "1")
    keys = block(source, STORE, "fn keys(")
    require(keys, STORE, "builder .m_cost(ARGON_MEMORY_KIB) .t_cost(ARGON_ITERATIONS) .p_cost(ARGON_LANES)",
            "let params = builder.build()", "Argon2::new(Algorithm::Argon2id, Version::V0x13, params) "
            ".hash_password_into_with_memory(")
    for call in ("m_cost", "t_cost", "p_cost", "hash_password_into_with_memory"):
        one(keys, rf"\.{call}\s*\(", STORE)


def inflow(root):
    fixture = one(read(root, FIXTURES), r"^- sapling-self-only/orchard [^\n]*(?:\n  [^\n]*)*", FIXTURES)
    require(fixture[0], FIXTURES, "The current refusal is SpendError::OrchardInflow.")
    require(read(root, PROTOCOL), PROTOCOL, "| Orchard net inflow | `SpendError::OrchardInflow` |")
    source = read(root, SPEND)
    one(block(source, SPEND, "pub enum SpendError {"), r"^ +OrchardInflow,", SPEND)
    require(block(source, SPEND, "fn require_no_orchard_inflow("), SPEND,
            "if output_zat > input_zat { Err(SpendError::OrchardInflow) } else { Ok(()) }")
    require(block(source, SPEND, "fn validate_pool_balance("), SPEND,
            "if pool == ReviewPool::Orchard { require_no_orchard_inflow(input_zat, output_zat)?; }")
    require(block(read(root, SPEND_POOLS), SPEND_POOLS, "pub(super) fn analyze_pool("), SPEND_POOLS,
            "validate_pool_balance(pool, input_zat, output_zat, declared)?;")


def admission(root):
    doc = read(root, ARCH)
    listed = []
    required_groups = {"Shared admission/storage": "vault_native_status",
                       "Signing": "vault_sapling_new_funds"}
    for group in ("Shared admission/storage", "Presentation", "Signing"):
        row = one(doc, rf"^\| {group} \| ([^|\n]+) \|$", ARCH)[1]
        if group in required_groups and f"`{required_groups[group]}`" not in row:
            raise ValueError(f"{ARCH}: missing {required_groups[group]} in {group}")
        for item in row.split(","):
            if not re.fullmatch(r"`\w+`", item.strip()):
                raise ValueError(f"{ARCH}: malformed admission code in {group}")
            listed.append(item.strip()[1:-1])
    require(doc, ARCH, "| Biometric policy | All exact entries of `biometricPolicyChangeCodes`")
    source = read(root, ADMISSION)
    require(source, ADMISSION, "code = _allowedString(buffer, credentialAdmissionCodes);")
    direct = one(source, r"^const credentialAdmissionCodes = \{([^{}]+)\};", ADMISSION)[1]
    generated = one(read(root, REFUSALS), r"^const vaultCredentialAdmissionRefusalCodes = <String>\{([^{}]+)\};",
                    REFUSALS)[1]
    for spread in ("...biometricPolicyChangeCodes,", "...vaultCredentialAdmissionRefusalCodes,"):
        one(direct, re.escape(spread), ADMISSION)
        direct = direct.replace(spread, "")
    for body, path, mandatory in ((direct, ADMISSION, "vault_native_status"),
                                  (generated, REFUSALS, "vault_sapling_new_funds")):
        if not re.fullmatch(r"(?:\s*'\w+',)+\s*", body) or f"'{mandatory}'" not in body:
            raise ValueError(f"{path}: malformed code set or missing {mandatory}")
    actual = re.findall(r"'(\w+)'", direct + generated)
    if len(set(listed)) != len(listed) or sorted(listed) != sorted(actual):
        raise ValueError(f"{ARCH}: duplicate or divergent admission codes {sorted(set(listed) ^ set(actual))}")


def switches(root):
    require(read(root, ARCH), ARCH,
            "On Android, switch reservation precedes the OS root borrow; on iOS, `VaultStore.swift` reserves "
            "`storageGate.reserveOwner()` and binds the base cache before starting `protectedRelay.beginSwitch`.",
            "Android (`AndroidWalletSession.kt`) begins the credential work ticket and calls `relay.admitBound` "
            "before reserving `ScopeKind.NETWORK`, whereas iOS (`VaultStore.swift`) reserves "
            "`storageGate.reserveOwner()` first, binds the current base cache via `vault_network_bind_current` "
            "on its worker queue, and then begins the credential work ticket and calls `protectedRelay.beginSwitch`.")
    for path, declaration, calls in (
        (ANDROID, "fun switchNetwork(", ("privateWorkEffects.begin(PrivateWorkCode.CREDENTIAL)",
                                         "relay.admitBound(", "reserveScope(ScopeKind.NETWORK,")),
        (IOS, "func switchNetwork(", ("storageGate.reserveOwner()", "vault_network_bind_current(",
                                      "workEffects.begin(VAULT_WORK_CREDENTIAL,", "protectedRelay.beginSwitch(")),
    ):
        body = block(read(root, path), path, declaration)
        positions = [one(body, re.escape(call), path).start() for call in calls]
        if positions != sorted(positions):
            raise ValueError(f"{path}: unexpected switch reservation order")


def presentation(root):
    require(read(root, SECURITY), SECURITY,
            "Flutter decodes shape and bounds and never recomputes admission, topology, flags or signing authority; "
            "for display only, it derives presentation-only aggregate getters (`shieldedValueIncreaseZat` in "
            "`SpendReview` and `NativeSigningRoundReview`, clamping net decrease to zero, and `internalOutputZat` "
            "in `NativeSigningRoundReview`) by folding the verified Rust pool balances or member values.")
    spend = block(read(root, REVIEW), REVIEW, "final class SpendReview {")
    require(block(spend, REVIEW, "int get shieldedValueIncreaseZat {"), REVIEW,
            "final increase = poolBalances .where( (balance) => balance.pool == SpendPool.orchard || "
            "balance.pool == SpendPool.ironwood, ) .fold<int>( 0, (sum, balance) => "
            "sum + balance.outputZat - balance.inputZat, ); return increase > 0 ? increase : 0;")
    review = block(read(root, ROUND), ROUND, "final class NativeSigningRoundReview {")
    require(review, ROUND, "int get shieldedValueIncreaseZat => members.fold( 0, (sum, member) => "
            "sum + member.review.review.shieldedValueIncreaseZat, );",
            "int get internalOutputZat => members.fold( 0, (sum, member) => sum +",
            "member.review.review.internalOutputs) .fold<int>( 0, (memberSum, output) => "
            "isIntermediateOutput(member.ordinal, output) ? memberSum : memberSum + output.amountZat,")


def check(root):
    for verify in (transport, credentials, inflow, admission, switches, presentation):
        verify(root)


if __name__ == "__main__":
    try:
        check(ROOT)
    except (OSError, ValueError) as error:
        sys.exit(f"Documentation invariant failed: {error}")
    print("Verified transport, credentials, Orchard refusal, admission codes, switch order and display totals.")
