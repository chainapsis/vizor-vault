# Offline Signer Product UX

This specification defines the proposed product experience of the Android/iOS offline signer and its QR relationship with Vizor. It is design-approval material. It does not authorize implementation, define a TEX authorization protocol or establish support for real funds. The clickable wireframe is [design/wireframes/index.html](../design/wireframes/index.html); every screen ID below is one of its routes. The product is presented to people as **Vizor Vault**; Vault is the internal name and does not appear in the product UI. [PRODUCT_ACCEPTANCE.md](PRODUCT_ACCEPTANCE.md) owns acceptance and [SECURITY.md](SECURITY.md) owns threat assumptions.

Ordinary single-transaction signing and basic wallet tasks are primary. [CORE_TRANSACTION_CONTRACT.md](CORE_TRANSACTION_CONTRACT.md) includes native ZIP-317 Max, self payments, multiple inputs, zero/multiple change and Immediate Orchard-to-Ironwood migration. Private scheduled migration and its Orchard denomination split are deferred pending phone-to-phone QR measurements; no standalone split entry is included in this MVP. Multiple recipients share that transaction contract. Independent batches and linked TEX remain separate, with TEX lower priority. Prototype routes never grant native capabilities or establish app acceptance.

## Appearance setting

Settings includes **Theme** with System (default), Light and Dark. One non-secret
app-wide preference survives reopening and is shared across networks and wallet
contexts. A selection changes Flutter only after native storage acknowledges it;
a failed save keeps the previous acknowledged mode and offers retry. System
follows the phone's appearance. Native private views and the opaque privacy
cover use the app's selected colors without another authentication or a new
private operation. Capture, concealment and cleanup rules are unchanged. OS
credential prompts and keyboards are not app-owned color surfaces.

## QR screen setting

**Close QR screens automatically** is OFF by default and applies to new QR
exchanges. With OFF there is no scan/review/response/account/address countdown;
explicit exit and actual background still hide and retire the correct owner.
ON uses the existing native deadlines and final-minute countdowns. Existing
exchanges and retained-response/continuation lineage keep their captured policy.
Enabling saves without a prompt; disabling requests the device credential once
while the visible/saved value stays ON. Cancellation keeps ON. A storage retry
stays in Settings and never becomes a wallet-corruption/removal screen. See the
[native lifetime contract](QR_TRANSPORT.md#qr-presentation-lifetime).

## Experimental verification setting

Settings has an **Experimental** section with **One-time address verification**,
default OFF. Changing it needs no authentication and does not change the
account QR or require reconnecting Vizor. Vizor can prepare supported requests
for an existing paired account; the Vault decides whether to accept them.
Local OFF refuses one-time requests before review or a credential prompt,
regardless of the online wallet's settings. The refusal explains that the feature is
off and offers **Open Vault Settings**. Ordinary signing and voting retain their
existing flow. The account QR contains no feature value. An unavailable current
pairing is repaired by reconnecting the same account in Vizor, preserving its
history and funds. Experimental verification remains an opt-in for small-value
attended testing rather than a formal release claim.

## Experience principles

- The signer shows only what it derives locally: parsed requests, vault-derived ownership and its own state. It never shows a balance, fiat price, history, chain tip, confirmation, sync state or "latest" claim.
- "Offline mode" names how the phone is operated. It is not evidence that every radio is off. Creation shows screen-lock and offline preparation guidance plus a measured native key profile; restore performs one noninteractive profile probe before native entry. Neither is a hardware guarantee.
- Approval is a deliberate action on the exact, immutable review. The OS authentication that follows controls key access; it does not approve content. Displaying a review never opens the prompt.
- Cancel, backgrounding and timeout end an in-progress authorization. Errors never trigger automatic retry or re-signing.
- The signer ends at Signed. Vizor verifies, proves, finalizes, submits, reconciles partial submission and shows confirmation.
- Recovery words are created, shown, entered and confirmed only on dedicated native screens. Secrets never enter Dart, MethodChannel, logs, clipboard, snapshots or backups.
- Host summaries, labels and fee suggestions are untrusted. Unsupported input fails closed before approval. No blind or hash signing.
- Product data moves between the apps only by QR. No share sheet, clipboard, deep link, Bluetooth, NFC, USB or network.

## Presentation

The current presentation follows the Vizor ink direction in [DESIGN.md](../DESIGN.md): locally bundled Young Serif for display headings, Geist for interface text and Geist Mono for full addresses and exact amounts. Welcome uses the approved dark seal scene with “Vizor Vault” and “Your Zcash, under seal.” Home uses the vector signing dial and the selected account’s actual metadata. The Welcome illustration and seal app icon are user-approved final assets. The clickable wireframe predates this system; its route/state map is historical. Current actions, deliberate approval and request flow follow DESIGN.md; transaction admission follows CORE_TRANSACTION_CONTRACT.md.

Home has one vector dial as its Scan request action, an actual-network label, existing priority guidance and two lower tiles; it has no artwork picker or second scan bar. Appearance contains Theme only.

First-run Home leads with **Connect a wallet app**; the connected signing flow keeps **Scan request**. Account export and address verification remain deliberate tasks. Payment review follows Vizor's amount, recipient, message and fee rows, with verified signer-only facts separated as DESIGN.md specifies. TEX's historical connected funding-to-payment rail remains a separate lower-priority study.

Reviewer controls, capability labels and simulated native events sit outside the phone surface. The prototype opens on Home for design review; this bypass is not an onboarding or custody policy. At large text sizes, content and actions reflow and scroll instead of shrinking the type.

## Capability inventory

**Implemented** names the software boundary actually connected and tested; it does not imply physical-device acceptance. Native component tests, Flutter tests and whole-app tests provide different evidence. **Proposed** means designed here, not built. **Unresolved** needs a protocol, security or product decision first. **Unsupported** is out of scope.

| Area | Function | Status | Routes |
| --- | --- | --- | --- |
| Onboarding | Creation guidance, one measured protection probe, unsupported block | Implemented runtime setup gate; physical validation pending | ONB-01, ONB-02, ONB-03 |
| Vault | Create, restore, backup confirmation, phrase viewing on native screens | Native create/restore/confirmation connected to Flutter; both platforms use a separate protected read and native phrase pages; app custody/authentication evidence is synthetic | VLT-01, VLT-02, VLT-03 |
| Vault faults | Invalidated, unreadable, missing key; possible phrase exposure | Typed protected missing/corrupt faults block custody after exact cleanup; public observation retry and separate device-fault/exposure guidance are connected. Deliberate native deletion and exact-receipt/fresh-empty state clearing are connected on both platforms; full invalidation and physical recovery acceptance remain outstanding | VLT-04 |
| App entry | Native six-digit selected-wallet entry and lifecycle retirement | Public occupancy chooses Welcome or native entry, never Home authority. Confirmed entry installs the selected viewing identity; actual background/Lock requires entry again. Signing and phrase viewing retain fresh OS-protected intents; consented account QR uses only that selected viewing identity. No biometric alternative | LCK-01 |
| Home, Security | Account summary, operating status, recovery entry | Locked/empty storage shells, account-reveal entry and deliberate phrase-viewing warning implemented. Native viewing connected on both platforms | HOME-01, SEC-01 |
| Account export | UFVK reveal warning and account QR | Connected viewing-only native export after explicit reveal-button acknowledgement, with no wallet PIN or OS authentication, and bounded Flutter QR; Android synthetic-custody app lane and independent pixel decoding. Private companion iOS native import and locked restart verified with public synthetic input; physical camera acceptance pending | ACC-01, ACC-02 |
| Birthday handoff | Start height for Vizor scanning | Vault optionally shares a selected Mainnet start height; Vizor asks the user to confirm or move it earlier during import. It is not a chain-height attestation | ACC-02 |
| Receive check | Local ownership of a scanned address | Keyless native scan, stopped-camera verification against paired Orchard/transparent viewing data and a full-original-address result; complete ownership, change, incomplete coverage, mismatch, unsupported and network outcomes remain distinct. Synthetic-custody app evidence; physical camera/authentication pending | RCV-01 |
| Camera and scan | Permission, bounded multi-part scan, scan errors | Implemented (software; no physical acceptance) | SCN-01, SCN-02 |
| Ordinary review | Immutable review, memo inspection, discard | Native-derived ordinary review connected to Flutter with complete values, safe memo text/bytes and exact discard; synthetic-custody app lanes on both platforms | REV-01, REV-03 |
| Fee detail | Recomputed per-transaction fee | Native ordinary review recomputes value balance; Flutter displays exact amount, fee, debit and owned change. This does not establish a live market quote or current chain validity | REV-02 |
| Multiple recipients | One transaction with several full recipient disclosures | Shared single-transaction contract; the historical bounded profile retains separate native/app evidence. Admission and acceptance remain specific to the paired capabilities and release | MUL-01 |
| Independent payment batch | Ordered review, per-item details and memo, aggregate fees, one proposed approval | Separate prior software evidence and acceptance; a shared single-transaction capability does not advertise independent batches | BAT-01, BAT-02, BAT-03, BAT-04, BAT-05 |
| Transparent and TEX review | One recipient with verified total fee and change; linked mechanics in Details | Native operation validation and signing implemented; current-source Companion UI and paired-app acceptance remain separate open gates | TEX-01, TEX-02 |
| Transparent and TEX approval | One immutable operation review and one fresh protected signing approval | Native whole-operation binding implemented; platform and paired-app acceptance must be reverified for the current wire contract | TEX-03 |
| Approve a request | Approval, OS key unlock, native signing | Slide to sign, or deliberate assistive-technology activation, is bound to the immutable review. Fresh native protected retrieval/signing follows; actual Android/iOS app lanes use synthetic authentication. OS enforcement remains unverified | SGN-01, SGN-02 |
| Response | Response QR and signed handoff | Transient Flutter QR and acknowledged handoff connected; actual app screenshots independently decode to fresh native signatures/effects on both platforms | SGN-03, SGN-04 |
| Rejections | Session, account, network, pool, plan, parse, post-unlock check | Partly implemented (synthetic parse/policy only) | ERR-01 |
| Authorization ended | Denied, cancelled, background, timeout, lockout | Proposed | ERR-02 |
| Settings | Fixed network/account, update guide, lock | Flutter settings and maintenance guidance connected; platform distribution and update acceptance unresolved (D9) | SET-01, SET-02 |
| Erase, retire | Confirmed removal of app custody | Native final warning/acknowledgement and one-use deletion on both platforms; exact receipt plus fresh empty observation clears Flutter state. Both app lanes use synthetic custody; physical deletion remains unverified | SET-03 |
| Out of scope | More accounts, every Sapling spend or output, blind/hash signing, balance/history, radio/network product transport, share or clipboard export | Unsupported | None |

The historical reference profile accepts one bounded Ironwood-only testnet transaction (PCZT encoding v2, Ironwood note version 3, transaction V6 / NU6.3) with its original 120-second session. The current application receives single transactions and multi-transaction operations through `vv-round-request`, using the native-selected Mainnet or Testnet contract, verified Orchard/Ironwood producer shapes and separate native phases. The outer flat `vv-sign-request` and `vv-batch-request` paths are retired; the transaction profiles and inner signing-request validation remain. When automatic closing is ON, its scan, review and response caps are 120, 300 and 120 seconds; the separate authentication/signing cap is always 120 seconds. These are monotonic phase limits, not inactivity timers renewed by interaction. Pool labels and authorization types come from the parsed PCZT. A cycle-derived scan budget and physical QR usability remain separate acceptance work; TEX and transparent operations retain separate current-source application and producer acceptance. Any Sapling spend or output is rejected before review, including zero-value and dummy entries. A Sapling-only recipient must provide another Unified Address or a transparent address. A Unified Address with an Orchard receiver remains usable. A Unified Address with Sapling and transparent receivers but no Orchard receiver must be rejected before proposal creation, input reservation or signing-request creation. The application must not silently rewrite a requested source or recipient, or substitute another pool because the requested shielded route is unsupported; the presence of another UA receiver does not authorize that downgrade. Standalone transparent and TEX recipients retain their admitted profiles.

## Information architecture

- After verified backup and persistence, Home `HOME-01` has no bottom navigation. Its header settings control opens Settings `SET-01`, with Security `SEC-01` as a focused child page. Back returns through Settings to Home.
- Task flows open over Home: scan and review, account export, receive check.
- Onboarding and backup confirmation gate Home. A vault fault (`VLT-04`) replaces Home until resolved.
- Native states have no wireframe route: OS camera permission (NAT-PERM), OS authentication prompt (NAT-AUTH, placeholder in SGN-01), recovery-word create/restore/view/confirm screens (NAT-SEED, placeholders in VLT-02/VLT-03), app-switcher snapshot cover (NAT-SNAP) and OS settings pages. Vizor's partial-submission handling (COMP-TEX) is an annotation only.

The current Flutter presentation follows the Vault system in [DESIGN.md](../DESIGN.md). The earlier wireframe remains a historical reference for screen IDs. Welcome offers create and restore separately. Creation shows two plain preparation tasks (screen lock and staying offline), with OS updates and private-space guidance in Details, then the explicit protection screen and native recovery gate. There is no checkbox acknowledgement gate. Restore skips preparation and performs exactly one noninteractive capability probe: an explicitly available StrongBox profile, otherwise a separately measured available TEE profile, or the current iOS device-passcode profile proceeds directly to native restore. Unsupported, malformed or unverified results remain on the existing protection guidance for retry. Creation and restoration choose protection automatically; there is no profile picker. A selected Home grants viewing access only, never reusable signing or phrase authorization.

## Cold entry and protected intents

A stored vault with one or more occupied slots opens a native six-digit wallet passcode screen. An empty store shows the existing Welcome with no passcode-entry button. The keypad has no setup action. Adding a wallet is available only from an opened wallet's Settings **Add another wallet** action. It opens Welcome while keeping that wallet open, so Back returns to Settings. Welcome Create/Restore checks capacity and transfers one-use native setup authority while locking; Prepare/Protection keep that intent without a new timeout. Cancelling after native recovery starts returns to numeric entry, so the user must unlock again to add. Early full refusal returns to the still-open Settings; a late refusal after locking returns to numeric entry. Cancelled entry waits for an explicit retry. Home appears only after the native selected key and process viewing context are ready. Creation/restoration use their final owned selection without a second passcode prompt. Actual background/lock closes the selected session and requires wallet entry again.

Scan request opens the camera directly. After capture stops, Verifying request checks the immutable request against that viewing identity without a prompt. Address ownership checking also has no protected read. Only the exact Slide to sign approval starts fresh signing authentication, over the unchanged review. The account QR reveal button acknowledges the disclosure and reveals the selected viewing context without a wallet PIN or OS authentication; phrase viewing retains its fresh protected action. Account QR is one static frame without playback controls; signed-response part labels remain unchanged. Address, recovery-word and removal surfaces use the same selected display name as Home and signing review. Actual background return repeats native wallet entry; a full-screen native modal alone does not end the session. Cancelled/denied/expired cold entry offers Unlock wallet; it never loops the prompt automatically. A storage or stale-generation fault follows the normal blocked recovery guidance and is not silently repaired with another protected read. Wallet passcodes do not replace fresh OS key-access authentication for signing or phrase viewing.

## Screen and state map

| ID | Purpose and content | Actions | Back / cancel | States |
| --- | --- | --- | --- | --- |
| ONB-01 | Vizor Vault heading; Your Zcash, under seal. subtitle; approved dark seal scene | Create wallet / Restore wallet | None | Light, dark, large text, removal notice |
| ONB-02 | Two-phone setup, screen lock, OS update, written backup and radio checklist | Confirm offline and run the protection check | ONB-01 | Native protection inspection may block setup |
| ONB-03 | Measured protection and connection facts for create and restore | Create or import with an available profile, Check again, About this check | ONB-02 | StrongBox, TEE, iOS Keychain, unsupported |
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
- The transaction expiry height is shown as a number with a note that the signer can't see chain height. Shared single-transaction scan, review, authentication/signing and response have separate native phase limits; the UI cannot renew them. Historical profiles retain their own original session deadline.
- Text scaling to 200% wraps content; actions stay in normal flow and nothing uses a fixed height.
- Erase and retire use a distinct outline treatment, name the consequence and require confirmation that the paper backup exists.
- A public metadata check cannot clear a fault confirmed during protected retrieval. Native custody missing/corrupt and cleanup uncertainty block private routes while permitting public guidance after the cleanup attempt settles. Guidance preserves its fault context and distinguishes a broken device from possibly exposed words; it does not retrieve keys or erase storage.

After an accepted non-final signing round, leaving through X, Cancel or Back asks whether to cancel the remaining requests. Dismissal preserves the current owner, prefix and original deadline. Confirmation drains the exact owner before leaving; background, lock and expiry do not wait for this dialog. Final Done still ends the exchange without a Home redisplay card.

Android wallet saving keeps its existing screen-lock prompt and explains that it protects this wallet on this phone. Native passphrase entry explains, on the same screen, that a different passphrase opens a different valid wallet and that recovery needs both the words and exact unsaved passphrase. No new step or authentication point is added.

## Native custody, recovery and authentication boundaries

| Concern | Android candidate | iOS candidate | Both platforms |
| --- | --- | --- | --- |
| Key protection | AES wrapping key in measured StrongBox, otherwise measured TEE automatically (D4 resolved); selected profile recorded; software, unknown and Android 11 or earlier unsupported; credential-only auth-per-use policy | Device-only Keychain item, `WhenPasscodeSetThisDeviceOnly` with `.devicePasscode` | Current platform-specific custody identities are bound to one network; noncurrent protected items have no query, migration, removal or warning path; no change to an existing record’s profile or biometric alternative |
| Per-request unlock | Auth-per-use Keystore operation | Fresh, nonreused authentication context per approved request | Native owner binds account, request bytes, review, expiry; one use. Batch scope remains D1 |
| Secret screens | Secure window, overlay/obscured-touch defenses, system keyboard with no personalized learning, suggestions, autofill or content capture | App-wide third-party-keyboard block; no correction, spell checking, smart punctuation, autocomplete, autofill or state restoration; snapshot cover and recording/mirroring handling | BIP39 dictionary/checksum validation remains native; no words through Dart, MethodChannel, clipboard or logs; physical verification required |
| Backup and transfer | Backup exclusions validated | Keychain survival after app deletion observed | Cloud backup and transfer never restore custody |
| Invalidation | Verify credential removal/change and permanent Keystore invalidation under the selected policy | Verify passcode removal/change and device-only Keychain behavior | Credential-only policy makes no biometric-enrollment invalidation claim; use VLT-04 and phrase restore, never automatic delete or reinstall |
| Bridge | Kotlin JNI or direct native ABI | Swift C ABI | Same session owner; Dart gets opaque handles |

These are platform candidates, not established guarantees. The walkthrough retains the selected simulated Android or iOS profile; Security never substitutes StrongBox for an iOS selection. Unknown/software Android protection and Android 11 or earlier block custody. D4 is resolved: measured StrongBox is preferred and measured TEE is the automatic alternative when StrongBox does not pass, without a user choice. Their protection levels remain distinct and the chosen profile is retained. iOS device-only Keychain policy is not a claim that Zcash signing runs inside the Secure Enclave. Possible phrase exposure calls for a fresh wallet on another prepared signer and a Vizor-assisted fund move before retiring the old wallet; it must not overwrite the only usable old vault first.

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
| [ZIP 317](https://zips.z.cash/zip-0317) | Rev0 Active, Rev1 (NU6.3) Draft, Rev2 Draft; 5,000 zats × max(2, logical actions); not congestion pricing | `fee_zatoshi` sums step fees; UI shows the total only | Rust recomputes each PCZT's checked fee. Fee size never blocks a payment: below or at the Rev0 reference has no warning; above it shows a small amber warning immediately below Network fee: Higher than the usual network fee. For a batch, compare each item with its own reference and warn if any exceeds it. Dart displays the required Rust `fee_above_standard` boolean without recalculating the threshold. Balance, MAX_MONEY, overflow and voting's fixed 1-zat checks remain. A fee change is a new request. |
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

- Account 0 remains the current account scope. Historical testnet/Ironwood-only reference results retain their own evidence; mainnet and the existing Orchard/Ironwood producer shapes are now core requirements under CORE_TRANSACTION_CONTRACT.md. Render self payments, every internal output and pool movement distinctly. No-change review must not claim knowledge of the online wallet's entire balance. These requirements await unified implementation and acceptance.
- Fixture fees, heights, addresses and txids are synthetic and are not a fee oracle.
- When automatic closing is ON, the shared single-transaction path has a 300-second review phase and 120-second scan/response/account-reveal phases. OFF removes those QR timers; authentication/signing always remains capped at 120 seconds. Native recovery create/restore/confirmation/dice input and passphrase editing/retry-ready have no app countdown, while an actual recovery submission receives one fresh maximum-300-second work budget. Phrase viewing has one maximum-120-second authentication/read/derivation action; successful word display is untimed until Done, exit, background/lock or capture retirement. The native recovery profile uses 24 English BIP39 words with no passphrase; dedicated create/restore/confirmation and protected phrase-viewing screens are connected.

## Open decisions

- D1: Production batch authorization and response protocol, including independent batches versus linked TEX plans.
- D2: Production detail-open gates; the walkthrough requires every independent item and both TEX steps to be opened.
- D3: Vault shares an optional Mainnet wallet-start hint in account key 22; Vizor still confirms the imported block-height value. Unknown, Testnet and passphrase contexts use manual guidance.
- D4 (resolved): Android automatically uses measured StrongBox, otherwise separately measured TEE. No profile choice is shown. Software, unknown/unverified protection and Android 11 or earlier are rejected; physical acceptance remains open.
- D5: Current multi-wallet entry uses a six-digit slot passcode and lifecycle retirement. Signing and phrase viewing retain fresh per-access native protection. Physical authentication and privacy acceptance remain pending. The wireframe unlock cover is reference material.
- D6: Whether denial or cancel keeps the review session or requires a rescan.
- D7: Native implementation default is 24 English BIP39 words and an empty passphrase. Create and create-with-dice require three random distinct confirmation positions; restore validates the entered words and checksum without another backup challenge. Physical recovery and accessibility acceptance remain to be verified.
- Android secret accessibility: expose word positions, field purpose, progress and nonsecret actions, but never actual words, typed prefixes, contextual suggestions or passphrases in app-owned nodes or events. TalkBack cannot speak these secret values, which can prevent independent backup/verification/restoration for blind users. API 34+ sensitive-view filtering does not make a self-declared accessibility service trusted. iOS VoiceOver behavior is unchanged by this Android decision. Physical accessibility acceptance remains open.
- D8: Shared native phase caps are implemented as described above; physical scan and review usability acceptance remains open.
- D9: Android and iOS distribution and update lanes.
- D10: Product name and mark.

### Native recovery-word presentation

Restore displays the current word and its number, with local suggestions beside the system keyboard. A unique prefix shows a dim completion that still needs Return or Space; ambiguous prefixes never advance automatically. After word 24, **Check your 24 words** opens the full numbered, editable review. Checksum errors stay there for correction. Restore does not repeat the creation backup challenge. Creation backup and authorized Seed Phrase viewing show words 1–12 and 13–24 on two pages. Restore review and the dice starting-word view keep all 24 words on one scrollable card. Enlarged text can reduce the column count while preserving the word size. Authentication points, native-only custody, keyboard privacy, paste/capture handling and cleanup rules remain unchanged; successful Settings word display is untimed without keep-awake, while background, lock, exit or capture still conceals and erases it.


### Name and profile image

Name and Profile image open the shared Settings bottom sheet. Edits stay in a local draft until Save succeeds; Cancel, Close or Back keeps the saved value. Use Account 0 updates only the name draft, and Save applies it. Profile image offers fifteen bundled choices with IDs `01`–`15`, with no image import. The base wallet shares its choice across Mainnet and Testnet. A passphrase wallet uses the default image and cannot select a base-wallet image. Home and Settings render only an acknowledged choice; a rejected public metadata record stays unavailable until the user explicitly chooses and saves a current image. Profile metadata never enters a QR payload.


### Restored wallet start and Connect

Restore collects wallet start inside native recovery after the 24-word check
and before PIN setup. Unknown is the default; month/year and a bounded exact
block height are alternatives. Create/dice continue to use their saved creation
month. This changes neither signing admission nor PIN attempt accounting.

For Mainnet base wallets, Connect uses the actual account QR receipt as the
height authority. A matching selected-session/network preview permits a created
or selected month plus `Shared as block {height}`. Direct height, failed preview,
and mismatched preview use `Wallet start: block {height} or earlier` when the
receipt carries a height. Unknown/Testnet/hidden retain their existing manual
copy, without claiming a height was shared. Heights are ungrouped decimal.

How to connect groups steps by phone: other phone (choose Vault), this phone
(show QR), other phone (confirm account/network, then confirm wallet start).
The existing earlier-date footnote remains. A supplied value appears in Vizor
as a block-height number, not a reconstructed calendar date. No extra two-phone
page or scan-confirmation gate is added.
