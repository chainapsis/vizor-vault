# Offline Signer Product UX

This specification defines the proposed product experience of the Android/iOS offline signer and its QR relationship with Vizor. It is design-approval material. It does not authorize implementation, define a TEX authorization protocol or establish support for real funds. The clickable wireframe is [design/wireframes/index.html](../design/wireframes/index.html); every screen ID below is one of its routes. The product is presented to people as **Vizor Vault**; Haze is the project codename and does not appear in the product UI. [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) owns acceptance and [SECURITY.md](SECURITY.md) owns threat assumptions.

Ordinary single-transaction signing and basic wallet tasks are the primary implementation scope. Apply their shared hierarchy and components first; multiple-recipient, independent-batch and linked TEX examples remain separate support profiles, with TEX lower priority. Prototype routes never grant native capabilities or establish app acceptance.

## Experience principles

- The signer shows only what it derives locally: parsed requests, vault-derived ownership and its own state. It never shows a balance, fiat price, history, chain tip, confirmation, sync state or "latest" claim.
- "Offline mode" names how the phone is operated. It is not evidence that every radio is off. Device preparation is a user checklist plus a measured native key profile, not a hardware guarantee.
- Approval is a deliberate action on the exact, immutable review. The OS authentication that follows controls key access; it does not approve content. Displaying a review never opens the prompt.
- Cancel, backgrounding and timeout end an in-progress authorization. Errors never trigger automatic retry or re-signing.
- The signer ends at Signed. Vizor verifies, proves, finalizes, submits, reconciles partial submission and shows confirmation.
- Recovery words are created, shown, entered and confirmed only on dedicated native screens. Secrets never enter Dart, MethodChannel, logs, clipboard, snapshots or backups.
- Host summaries, labels and fee suggestions are untrusted. Unsupported input fails closed before approval. No blind or hash signing.
- Product data moves between the apps only by QR. No share sheet, clipboard, deep link, Bluetooth, NFC, USB or network.

## Presentation

The shipped presentation follows the Haze design system in [DESIGN.md](../DESIGN.md): locally bundled Newsreader for the Welcome headline and threshold status headlines, Geist for interface text and Geist Mono for addresses and identifiers, the Vizor Vault lockup, the crimson seal for signing, and the Welcome ink scene limited to threshold screens and Home's horizon band. The clickable wireframe predates that system; its Vizor colors, Young Serif covers and signet-ring motif are historical references only.

Home has one focal action: scan a signing request. Account export and address verification are secondary rows. Payment review leads with the amount and recipient, then groups fees, total debit and change. TEX uses a connected funding-to-payment rail so the temporary wallet address and the final recipient are distinct. Step details remain available before approval.

Reviewer controls, capability labels and simulated native events sit outside the phone surface. The prototype opens on Home for design review; this bypass is not an onboarding or custody policy. At large text sizes, content and actions reflow and scroll instead of shrinking the type.

## Capability inventory

**Implemented** names the software boundary actually connected and tested; it does not imply physical-device acceptance. Native component tests, Flutter tests and whole-app tests provide different evidence. **Proposed** means designed here, not built. **Unresolved** needs a protocol, security or product decision first. **Unsupported** is out of scope.

| Area | Function | Status | Routes |
| --- | --- | --- | --- |
| Onboarding | Device checklist, measured protection profile, unsupported block | Implemented runtime setup gate; physical validation pending | ONB-01, ONB-02, ONB-03 |
| Vault | Create, restore, backup confirmation, phrase viewing on native screens | Native create/restore/confirmation connected to Flutter; both platforms use a separate protected read and native phrase pages; app custody/authentication evidence is synthetic | VLT-01, VLT-02, VLT-03 |
| Vault faults | Invalidated, unreadable, missing key; possible phrase exposure | Typed protected missing/corrupt faults block custody after exact cleanup; public observation retry and separate device-fault/exposure guidance are connected. Deliberate native deletion and exact-receipt/fresh-empty state clearing are connected on both platforms; full invalidation and physical recovery acceptance remain outstanding | VLT-04 |
| App lock | Native access protection and lifecycle concealment | Cold launch and actual background return request native OS entry authentication before Home; cancellation exposes an explicit retry. Android entry authentication is keyless and separate from custody. Every key access still uses fresh native protection; there is no custom PIN or reusable key authorization. Software evidence is synthetic; physical OS authentication remains unverified | LCK-01 |
| Home, Security | Account summary, operating status, recovery entry | Locked/empty storage shells, account-reveal entry and deliberate phrase-viewing warning implemented. Native viewing connected on both platforms | HOME-01, SEC-01 |
| Account export | UFVK reveal warning and account QR | Connected protected native export and bounded Flutter QR; Android synthetic-custody app lane and independent pixel decoding. Private companion iOS native import and locked restart verified with public synthetic input; physical camera acceptance pending | ACC-01, ACC-02 |
| Birthday handoff | Start height for Vizor scanning | Unresolved (D3) | ACC-02 |
| Receive check | Local ownership of a scanned address | Keyless native scan, stopped-camera/fresh protected verification and full-address result connected on both platforms; external, internal/change and not-owned are distinct. Synthetic-custody app evidence; physical camera/authentication pending | RCV-01 |
| Camera and scan | Permission, bounded multi-part scan, scan errors | Implemented (software; no physical acceptance) | SCN-01, SCN-02 |
| Ordinary review | Immutable review, memo inspection, discard | Native-derived ordinary review connected to Flutter with complete values, safe memo text/bytes and exact discard; synthetic-custody app lanes on both platforms | REV-01, REV-03 |
| Fee detail | Recomputed per-transaction fee | Native ordinary review recomputes value balance; Flutter displays exact amount, fee, debit and owned change. This does not establish a live market quote or current chain validity | REV-02 |
| Multiple recipients | One transaction with several full recipient disclosures | Separate bounded core and independent-host pipeline covers 2..4 recipients, including original-PCZT signatures, real proofs and final effects. Mobile/native and companion application admission remain closed | MUL-01 |
| Independent payment batch | Ordered review, per-item details and memo, aggregate fees, one proposed approval | Unresolved (no batch envelope or mobile signing) | BAT-01, BAT-02, BAT-03, BAT-04, BAT-05 |
| TEX review | Linked overview and per-step detail | Unresolved (no transparent/TEX support) | TEX-01, TEX-02 |
| TEX approval | Batch versus per-round approval | Unresolved (D1) | TEX-03 |
| Approve a request | Approval, OS key unlock, native signing | Ordinary approval requires a continuous 1200ms hold, or deliberate assistive-technology activation, bound to the immutable review. Fresh native protected retrieval/signing follows; actual Android/iOS app lanes use synthetic authentication. OS enforcement remains unverified | SGN-01, SGN-02 |
| Response | Response QR and signed handoff | Transient Flutter QR and acknowledged handoff connected; actual app screenshots independently decode to fresh native signatures/effects on both platforms | SGN-03, SGN-04 |
| Rejections | Session, account, network, pool, plan, parse, post-unlock check | Partly implemented (synthetic parse/policy only) | ERR-01 |
| Authorization ended | Denied, cancelled, background, timeout, lockout | Proposed | ERR-02 |
| Settings | Fixed network/account, update guide, lock | Flutter settings and maintenance guidance connected; platform distribution and update acceptance unresolved (D9) | SET-01, SET-02 |
| Erase, retire | Confirmed removal of app custody | Native final warning/acknowledgement and one-use deletion on both platforms; exact receipt plus fresh empty observation clears Flutter state. Both app lanes use synthetic custody; physical deletion remains unverified | SET-03 |
| Out of scope | Mainnet, more accounts, Sapling/transparent spends, blind/hash signing, balance/history, any network, share or clipboard export | Unsupported | None |

The current reference core accepts one bounded Ironwood-only testnet transaction profile (PCZT encoding v2, Ironwood note version 3, transaction V6 / NU6.3). Its QR session has a single 120-second deadline starting at scan begin and covering both accumulation and review. Orchard payment and viewing-key examples in these wireframes illustrate a possible future product profile; they do not expand the accepted core profile. Pool labels and authorization types must ultimately come from the parsed PCZT. The proposed five-minute inactivity timer is not current behavior. TEX and transparent authorization require a separate accepted protocol and implementation.

## Information architecture

- After verified backup and persistence, Home `HOME-01` has no bottom navigation. Its header settings control opens Settings `SET-01`, with Security `SEC-01` as a focused child page. Back returns through Settings to Home.
- Task flows open over Home: scan and review, account export, receive check.
- Onboarding and backup confirmation gate Home. A vault fault (`VLT-04`) replaces Home until resolved.
- Native states have no wireframe route: OS camera permission (NAT-PERM), OS authentication prompt (NAT-AUTH, placeholder in SGN-01), recovery-word create/restore/view/confirm screens (NAT-SEED, placeholders in VLT-02/VLT-03), app-switcher snapshot cover (NAT-SNAP) and OS settings pages. Vizor's partial-submission handling (COMP-TEX) is an annotation only.

The current Flutter presentation follows the Haze system in [DESIGN.md](../DESIGN.md). The earlier wireframe remains a historical reference for screen IDs. Welcome offers create and restore separately; both choices retain the preparation checklist, observed protection profile and native recovery gates. A locked Home does not create a reusable unlocked session.

### Operational journey

- **Return:** cold launch and actual background return automatically request platform authentication before Home. Android uses a keyless system entry prompt and iOS explicitly evaluates device-owner authentication before checking metadata. Cancellation leaves **Vault locked**, a primary **Unlock vault** retry and a quiet **Trouble unlocking?** help link. A healthy locked screen does not offer direct removal. Foreground navigation reuses verified public metadata; actual backgrounding invalidates it. No metadata snapshot authorizes key use. Missing/corrupt storage and cleanup faults retain separate recovery guidance.
- **Set up:** the preparation page explains the online wallet and offline signer roles. **Check device protection** starts one check and shows progress on the next page. An unsupported phone can retry or go Back; there is no production preview detour. Android TEE remains an explicit choice distinct from StrongBox. iOS displays its single available method without a redundant selector.
- **Recover:** enter words in native controls, review all 24 numbered positions, and replace one position without re-entering unaffected words. **Keep current word** leaves the saved index unchanged. Confirmation requires a complete, non-editing phrase and native checksum validation. Words, prefixes and answers stay native and retain their original expiry and cleanup boundaries.
- **Connect:** explain viewing access before revealing the account QR. Export does not prove that the wallet app imported or connected the account. The signer never claims online wallet state.
- **Sign:** present the immutable native review and require deliberate approval followed by native protected access. The signed response returns to the wallet app; it is not a broadcast receipt. Positive **My wallet scanned it** acknowledgement completes the local handoff.
- **Interrupt after signing:** immediately hide and erase the response, complete exact-owner cleanup, and retain only a fixed public warning on Home and before another scan. The wallet app may already hold a copy. This warning is process-scoped; it does not retain transaction content or prove whether a payment was submitted.
- **Understand protection:** Security separates the stored vault profile, authentication on key access, a fresh phone-capability check, and the user's responsibility for system radios. Capability checks never certify a device or rewrite the saved vault profile. Development acceptance labels belong in engineering records. Actual unsupported protection and the build's network restriction remain visible.

These choices draw on [AirGap's setup and recovery guidance](https://support.airgap.it/guides/step-by-step-guide/), [Polkadot Vault's offline signing model](https://wiki.polkadot.com/general/polkadot-vault/), and [Cupcake's companion flow](https://docs.cakewallet.com/cupcake/getting-started). References establish comparison patterns, not interchangeable custody guarantees or evidence that their released apps were executed here.

## Screen and state map

| ID | Purpose and content | Actions | Back / cancel | States |
| --- | --- | --- | --- | --- |
| ONB-01 | Haze mark, Your own path., ronin artwork; no subtitle | Create a wallet / Restore a wallet | None | Light, dark, large text, removal notice |
| ONB-02 | User checklist: OS updated, radios off, dedicated phone, private screen | Continue (validates) | ONB-01 | Error on submit |
| ONB-03 | Measured key profile result | Continue / Open screen lock settings, Check again | ONB-02 | StrongBox, TEE, iOS Keychain, unsupported |
| VLT-01 | Selected setup intent and exact observed protection profile | Create wallet or Restore wallet; deliberate alternate intent | ONB-03 | Available profile, native busy, cancelled, failed |
| VLT-02 | Native secure screen handoff; no words in wireframe | Finish (simulated) | Cancel to origin | Create, restore, view |
| VLT-03 | Backup confirmation on native screen | Confirm, Show words again | VLT-02 | Ask, mismatch, confirmed |
| VLT-04 | Typed storage status and separate recovery guidance | Inspect again for public observation failures; review recovery steps | Guidance returns to storage status | Missing, corrupt, inconsistent, unavailable, cleanup uncertain; device fault or possible exposure |
| LCK-01 | Wireframe locked cover | Reference-only unlock | None | Not a reusable key-access grant |
| HOME-01 | Offline mode, account, network, entry points | Scan; secondary account and address rows | Tab | Idle, after signing |
| SEC-01 | Profile, permissions, checklist, phrase | View phrase, Checklist, Lock now | Tab | One |
| ACC-01 | UFVK privacy warning | Show account QR, Cancel | HOME-01 | One |
| ACC-02 | Account QR placeholder, birthday note | Done | ACC-01 | One |
| RCV-01 | Scanned address ownership | Scan another, Done | HOME-01 | Owned, not owned, wrong network |
| SCN-01 | Camera rationale | Allow / Open settings | HOME-01 | Ask, denied |
| SCN-02 | Multi-part scan progress | Cancel scan / Scan again | HOME-01 | Scanning, wrong type, too large, camera error |
| REV-01 | Full ordinary review; exact amount, compact validated-pool detail, fee and memo rows in content | Hold to approve; top X cancels | Back discards | Standard, memo warning; quiet content fade; interrupted hold cancels |
| REV-02 | Fee basis and offline limit | Back to review | Origin review | Ordinary, TEX |
| REV-03 | Memo with visible control marks | Back to review | REV-01 | Text, direction marks, binary |
| MUL-01 | One transaction, three recipients; one fee and change set | Inspect recipients; proposed approval | Back discards | One |
| BAT-01 | Three independent transactions and aggregate debit | Continue, per-item details, fees, discard | Back discards | One |
| BAT-02 | Full individual payment disclosure | Next item, memo, Back to batch | BAT-01 | Payments 1, 2, 3 |
| BAT-03 | Exact batch scope and details-opened count | Open next missing item / Approve batch | BAT-01 | Gated by opened items |
| BAT-04 | Individual fees and batch total | Back to batch or selected item | Origin batch/item | All fees; payments 1, 2, 3 |
| BAT-05 | Safe memo for the selected batch item | Back to item | BAT-02 | Payments 1, 2, 3 |
| TEX-01 | Linked payment overview and steps | Continue to approval, Fee details, Discard | Back discards | One |
| TEX-02 | Per-step disclosure | Next/previous step | TEX-01 | Step 1, step 2 |
| TEX-03 | Approval of the payment | Open missing step detail / Approve 2-transaction payment | TEX-01 | Batch (proposed); current two-round flow is reference-only |
| SGN-01 | OS key-unlock handoff; no credential fields | Cancel | Cancel only | Ordinary, multiple recipients, independent batch, TEX |
| SGN-02 | Local signing progress | None | Background cancels | Ordinary, multiple recipients, independent batch, TEX |
| SGN-03 | Response QR placeholder | My wallet scanned it, Discard response | None | Ordinary, multiple recipients, independent batch, TEX |
| SGN-04 | Signed and handoff guidance | Back to home | None | Ordinary, multiple recipients, independent batch, TEX |
| ERR-01 | Request can't be signed | Back to home | HOME-01 | Session, account, network, pool, plan, conflicting spends, unreadable, post-unlock check |
| ERR-02 | Signing stopped | Back to review / Scan again | HOME-01 | Denied, cancelled, background, timeout, lockout, incomplete batch |
| SET-01 | Network, account, timeout, version | Update guide, Lock, Erase, Retire | Tab | One |
| SET-02 | Offline update guide | Done | SET-01 | One |
| SET-03 | Erase or retire confirmation dialog | Erase / Erase and retire, Cancel | Cancel, Escape | Erase, retire |

## Critical flows

1. First run: ONB-01 → ONB-02 → ONB-03 → VLT-01 → VLT-02 (create) → VLT-03 → HOME-01. Unsupported protection stops at ONB-03.
2. Ordinary signing: HOME-01 → SCN-01 → SCN-02 → REV-01 (REV-02, REV-03) → SGN-01 → SGN-02 → SGN-03 → SGN-04 → HOME-01 after signing.
3. TEX payment (proposed): SCN-02 → TEX-01 → TEX-02 → TEX-03 → SGN-01 → SGN-02 → SGN-03 → SGN-04.
4. Pairing and receive: HOME-01 → ACC-01 → ACC-02; HOME-01 → SCN-01 (address purpose) → SCN-02 → RCV-01.
5. Faults: SGN-01 → ERR-02 or typed VLT-04 after exact cleanup → public recovery guidance. Ordinary device faults describe restoration on another prepared signer; possible exposure describes a fresh wallet and migration. Neither path overwrites the current vault. Observation retry is available only when public inspection can resolve the failure. SCN-02 or SGN-02 → ERR-01 remains a separate operation rejection. Create and restore both require backup confirmation.
6. Retirement: SET-01 → SET-03 → ONB-01.
7. Independent batch (proposed): SCN-02 → BAT-01 → BAT-02 (BAT-04, BAT-05) → BAT-03 → SGN-01 batch → SGN-02 batch → SGN-03 batch → SGN-04 batch. Every item detail must be opened before the proposed approval.
8. Multiple recipients (proposed): MUL-01 → SGN-01 multi → SGN-02 multi → SGN-03 multi → SGN-04 multi. One transaction discloses all recipients with one fee and change set. It is separate from the independent batch and linked TEX plan.

## Input, error and recovery rules

- Every error names what happened, distinguishes response export from an in-memory partial signature and gives one next action. A stopped batch discards partial results and exports no response. No action re-signs automatically.
- Checklists and confirmations validate on submit, focus the first open item and keep the action enabled.
- Addresses appear in full in monospace, grouped in fours, never truncated. Amounts are exact integer zatoshis rendered as ZEC; fee detail also shows zatoshis.
- Memos are escaped and bidi-isolated. Direction and control characters render as visible code-point labels. A non-text memo shows all 512 bytes as hex.
- The transaction expiry height is shown as a number with a note that the signer can't see chain height. The implemented local scan/review/authorization timeout is 120 seconds from the original native request opening; the wireframe's 5-minute value remains a design placeholder.
- Text scaling to 200% wraps content; actions stay in normal flow and nothing uses a fixed height.
- Erase and retire use a distinct outline treatment, name the consequence and require confirmation that the paper backup exists.
- A public metadata check cannot clear a fault confirmed during protected retrieval. Native custody missing/corrupt and cleanup uncertainty block private routes while permitting public guidance after the cleanup attempt settles. Guidance preserves its fault context and distinguishes a broken device from possibly exposed words; it does not retrieve keys or erase storage.

## Native custody, recovery and authentication boundaries

| Concern | Android candidate | iOS candidate | Both platforms |
| --- | --- | --- | --- |
| Key protection | AES wrapping key in measured StrongBox; TEE is a separate profile (D4); software or unknown is unsupported | Device-only Keychain item, `WhenPasscodeSetThisDeviceOnly` with `.userPresence`; `.biometryCurrentSet` is a separate profile | Measured per device; no silent downgrade |
| Per-request unlock | Auth-per-use Keystore operation | Fresh, nonreused authentication context per approved request | Native owner binds account, request bytes, review, expiry; one use. Batch scope remains D1 |
| Secret screens | Secure window, overlay/obscured-touch defenses, keyboard restrictions | Snapshot cover, recording/mirroring handling; screenshot notice arrives after capture | No Dart, MethodChannel, clipboard or logs; physical verification required |
| Backup and transfer | Backup exclusions validated | Keychain survival after app deletion observed | Cloud backup and transfer never restore custody |
| Invalidation | Lock or enrollment change invalidates key | Passcode or enrollment change per profile | VLT-04 and phrase restore; never automatic delete or reinstall |
| Bridge | Kotlin JNI or direct native ABI | Swift C ABI | Same session owner; Dart gets opaque handles |

These are platform candidates, not established guarantees. The walkthrough retains the selected simulated Android or iOS profile; Security never substitutes StrongBox for an iOS selection. Unknown/software Android protection blocks custody. TEE support remains D4. iOS device-only Keychain policy is not a claim that Zcash signing runs inside the Secure Enclave. Possible phrase exposure calls for a fresh wallet on another prepared signer and a Vizor-assisted fund move before retiring the old wallet; it must not overwrite the only usable old vault first.

Distribution and updates remain D9. Android offline package transfer and iOS installation/signing constraints must be validated separately. The guide promises neither an offline iOS update lane nor key continuity across an upgrade. Release signing identity, an independent trust reference, rollback policy and native vault continuity must be established before executable update instructions replace this proposal.

## Data provenance

| Displayed value | Source | Rule |
| --- | --- | --- |
| Recipient, amounts, fee, change, memo, expiry height | Parsed PCZT in the native core | Recomputed; host summary ignored |
| Change, ephemeral and receive-address ownership | Vault derivation | Shown as verified only after local derivation |
| Account and network | Vault metadata bound to the request | Mismatch → ERR-01 |
| TEX dependency | Step 1 txid computed locally | Step 2 outpoint must match |
| Protection profile | Native measurement on this device | No model list or requested flag |
| Device checklist | User statement | Never presented as proof |
| "Signed" note | Transient local state | Cleared on lock; not chain status |

## Standards and fee source matrix (checked 2026-10-12)

| Topic | Standard and status | Vizor today | Signer design (proposal) |
| --- | --- | --- | --- |
| [ZIP 32](https://zips.z.cash/zip-0032) | Final; seed generation requires 256 bits of entropy | Not reviewed here | Native CSPRNG; initial native profile uses 24 English BIP39 words and an empty passphrase (D7) |
| [ZIP 316](https://zips.z.cash/zip-0316) | Rev0 Active, Rev1 Withdrawn, Rev2 Draft; a UFVK reveals incoming and outgoing activity for its receiver types and has no birthday | Imports the account | ACC-01 warning; account/network/receiver disclosure is product policy; birthday separate (D3) |
| [ZIP 317](https://zips.z.cash/zip-0317) | Rev0 Active, Rev1 (NU6.3) Draft, Rev2 Draft; 5,000 zats × max(2, logical actions); not congestion pricing | `fee_zatoshi` sums step fees; UI shows the total only | Per-step and total fees recomputed per PCZT; Ironwood revision unverified; a fee change is a new request |
| [ZIP 320](https://zips.z.cash/zip-0320) | Active wallet standard, not consensus; shielded-to-TEX uses a funding transaction to a wallet-owned ephemeral transparent output, then a transparent spend; transparent-funded TEX needs no extra funding transaction; no prompt count mandated | Two PCZTs; Keystone uses two QR rounds; submits parent then child; partial result possible | Linked review; batch approval is D1, not ZIP-mandated |
| [ZIP 203](https://zips.z.cash/zip-0203) | Expiry and dependency rules | Not reviewed here | Numeric expiry per step; no inferred mining-wait or ordering mandate |
| [ZIP 318](https://zips.z.cash/zip-0318) | Draft Orchard-to-Ironwood migration proposal | Not applicable | Not used for TEX |
| ZIP 313 | Obsolete | Not applicable | Not used |

## Transaction grouping

| Shape | Review unit | Fee and change | Submission consequence |
| --- | --- | --- | --- |
| One transaction, multiple recipients | One exact PCZT with all recipient addresses, amounts and memos | One transaction fee, expiry and change set | All outputs belong to the same transaction; confirmation remains Vizor-owned |
| Independent payment batch | Ordered list of independently valid PCZTs | Per-transaction values plus recomputed totals | Transactions may have different accepted, failed or unknown outcomes; no atomic batch claim |
| Linked TEX payment | Ordered parent and child PCZTs with a verified dependency | Per-step values; internal funding is not an additional external payment | Parent acceptance and child failure can leave a wallet-owned temporary output |

QR frames and transport rounds do not determine transaction count or approval scope. The current core supports one external recipient in one transaction; all three grouped examples are product proposals, not evidence of accepted transaction profiles.

## Multiple recipients in one transaction

MUL-01 uses the same three recipient amounts as the batch example, but places them in one transaction: 0.6500 ZEC to recipients, one 0.00025 ZEC fee, and 0.65025 ZEC total debit. The synthetic fee basis is five logical actions at 5,000 zats; it is not a fee oracle. All full recipient addresses and safe memos remain visible, followed by the one transaction's change, source account/network and expiry. Approval, local signing and response display use the `multi` variants of SGN-01 through SGN-04. Cancellation returns to this exact review.

This is a separate future multi-output profile. It does not reuse independent-batch authorization semantics and does not expand the current core's single external-output policy.

## Independent payment batch

The walkthrough uses three ordinary payments from Account 0 on testnet. It is deliberately separate from TEX: no item spends an output created by another item, and the UI uses an ordered list without a dependency connector.

| Item | Recipient amount | Fee | Total debit |
| --- | --- | --- | --- |
| Payment 1 | 0.2000 ZEC | 0.0001 ZEC | 0.2001 ZEC |
| Payment 2 | 0.3500 ZEC | 0.00015 ZEC | 0.35015 ZEC |
| Payment 3 | 0.1000 ZEC | 0.0001 ZEC | 0.1001 ZEC |
| Batch | 0.6500 ZEC | 0.00035 ZEC | 0.65035 ZEC |

Each item exposes the full recipient address, exact amount, source account/network/pool, full safe memo, fee and basis, locally verified change and numeric expiry. Batch totals never replace individual disclosure. Details-opened state is separate from the TEX step state and is not evidence of comprehension. The next action opens the next missing item until every detail screen has been opened.

A future canonical versioned batch manifest must bind item count and order, exact PCZT bytes, request/effect/review bindings, account, network, recipients, memos, fees, change, expiry and exact required signature sets. The initial batch policy uses one account and network and rejects duplicate or conflicting spends across items. Host labels and aggregate summaries cannot establish these properties. A changed item, order or byte creates a new review and authorization.

One deliberate batch approval may request one fresh native key-access operation scoped to that exact frozen manifest. It is not reuse of a single-transaction authorization or a generic Dart authentication callback. A new scan, discard, lock, background, timeout, request change or validation failure invalidates the whole batch. Cancellation or denial may return to the same immutable design review; no previous authorization is reusable.

Progress describes local rechecking, signing and response preparation only. Before complete response export, any item or packaging failure discards all partial in-memory results and exports no signed response. Exporting a complete response does not make the on-chain batch atomic. Vizor independently verifies and finalizes the complete set before submission, then persists each transaction's accepted, failed or unknown outcome and reconciles it before a retry. The signer offers no submission retry or resume.

The current single-request schema, singular external-output review, mobile owner and response format do not implement this manifest. Batch caps, cryptographic bindings, production authorization and host verification require a separate protocol milestone; the three-item example is not a production count limit.

## TEX linked payment

### Review

- One payment intent gets one overview (TEX-01) and full per-step disclosure (TEX-02): kind, source pool, destination, amount, fee and its basis, change, authorization type and expiry height.
- The proposed walkthrough requires opening both step details before batch approval. It tracks screens opened, not comprehension or a cryptographic review event. The count clears on a new scan, discard, lock, background or timeout. This default is subject to D2.
- The overview shows the recipient amount, summed network fee and total leaving the account. The internal funding output (recipient plus step 2 fee) appears on step 1 only and is never counted twice. Synthetic example: recipient 1.0000 ZEC; fees 0.0004 + 0.0001 = 0.0005 ZEC; total 1.0005 ZEC.
- Validation is local. Step 2 must spend the step 1 output at the locally computed txid:vout, the temporary address must derive from this wallet, and account, network and expiry must agree. A mismatch goes to ERR-01 (plan).
- Transparent-funded TEX has no funding step and becomes a single review once transparent inputs are supported.

### Approval and transport

- Payment steps are transactions. They are distinct from QR rounds and from camera frames.
- Vizor today: two QR rounds, each step reviewed and signed separately. TEX-03 rounds is a reference-only explanation, with no action that enters batch signing.
- Proposal (D1): one "Approve 2-transaction payment" and one fresh native unlock over a frozen plan, answered by one response with both signed steps. This needs a versioned plan that binds ordered exact PCZTs, effects, reviews, account, network, expiry, dependency outpoint, destination and aggregate fee, and that carries transparent as well as shielded authorization data. The current compact shielded-only response can't express step 2.
- Signing progress is local per-step state; the signer never knows whether a step was broadcast or mined.

### Partial submission (Vizor-owned)

- Vizor validates and finalizes both signed steps before network contact; cancelling before that has no chain effect.
- Vizor submits step 1 then step 2. If step 1 is accepted and step 2 fails or is unknown, funds can remain at the wallet-owned temporary address. This is not an atomic transfer.
- In the inspected implementation, unknown step-1 submission is `broadcast_unknown`; once step 1 is accepted, an incomplete step 2, including unknown submission, is `partial_broadcast`. Both require Vizor-side reconciliation before another payment. These states belong to the companion, not the offline signer.
- No verified durable resume queue exists. The signer promises no retry or resume and tells the user to check Vizor before paying again.

## Assumptions

- Account 0 and testnet remain the bounded initial scope. The current core profile is Ironwood-only. Orchard fixture layouts are future design examples pending a separate supported-profile decision.
- Fixture fees, heights, addresses and txids are synthetic and are not a fee oracle.
- The wireframe's 5-minute review value is a placeholder. Native requests and protected account reveal expire after 120 seconds; native recovery drafts after 300 seconds. The native recovery profile uses 24 English BIP39 words with no passphrase; dedicated create/restore/confirmation and protected phrase-viewing screens are connected. Phrase viewing has a separate 120-second original deadline including authentication; page changes never renew it.

## Open decisions

- D1: Production batch authorization and response protocol, including independent batches versus linked TEX plans.
- D2: Production detail-open gates; the walkthrough requires every independent item and both TEX steps to be opened.
- D3: Birthday handoff (Vizor entry or signer creation-date hint).
- D4: Whether TEE-only Android is a supported profile.
- D5: MVP default resolved to per-access native protection and lifecycle concealment, with no separate custom app PIN or reusable app-unlock credential. Physical authentication and privacy acceptance remain pending. The wireframe unlock cover is reference material.
- D6: Whether denial or cancel keeps the review session or requires a rescan.
- D7: Native implementation default is 24 English BIP39 words, empty passphrase and three random distinct confirmation positions for create and restore. Native UI, accessibility, recovery usability and physical acceptance remain to be verified.
- D8: Review and authentication timeout values.
- D9: Android and iOS distribution and update lanes.
- D10: Product name and mark.
