# Vizor Vault glossary

Use this glossary before writing a screen, a native prompt or an accessibility label. Choose the concept by what the person has to find or do. Write the whole message in each language. The terms below are reference forms, never fragments to concatenate.

**Decisions.** Use **금고** for one local vault in Korean and keep the product names **Vizor Vault** and **Vizor Wallet** intact (2026-12-23). Follow Vizor Wallet for **생체 인식** and **거래 전송**, and write **post-quantum** instead of Quantum-Safe in every language (2026-12-24). The other Korean and Simplified Chinese terms, including 保险库, are working proposals pending native review. English is the reference for meaning. Some labels below propose clearer wording than the existing UI. No example is approved release copy.

## Products and accounts

| Concept ID | English | 한국어 | 简体中文 | Use and boundaries |
| --- | --- | --- | --- | --- |
| `vizor_vault` | Vizor Vault | Vizor Vault | Vizor Vault | The offline signing app. Use the full name when asking someone to open, close or update the app. |
| `vizor_wallet` | Vizor Wallet | Vizor Wallet | Vizor Wallet | The companion app that prepares and broadcasts transactions. Name the app that should scan each QR code. |
| `vault_slot` | vault | 금고 | 保险库 | One of up to five local vaults on a phone. Each has its own PIN or password. Avoid 지갑, 보관함 and 钱包 here. |
| `account` | account | 계정 | 账户 | The account used to receive or sign. Changing accounts and switching vaults are different actions. |
| `passphrase_account` | passphrase account | 패스프레이즈 계정 | 密码短语账户 | An account opened with an optional BIP39 passphrase. Keep the Settings row and its spoken label neutral in both states. Avoid hidden, active or unlocked indicators. |
| `post_quantum_funds` | post-quantum funds | 포스트퀀텀 자금 | 后量子资金 | Funds at a post-quantum address. Keep the qualifier. A payment address is never a local vault. |
| `shielded` | shielded | 비공개 | 隐私 | Funds and addresses kept private on chain. Never write 비공개 키 or 隐私密钥, which read as a private key. Name the viewing key instead: 비공개 뷰잉 키, 隐私查看密钥. The opposite, transparent, is 공개 and 公开. |

**Wallet overlap.** The 2026-12-23 terminology notes record 포스트퀀텀 금고 and 后量子金库 for Wallet. When referring to that feature, name the feature or its address explicitly. Reserve bare 금고 in Vizor Vault for a local vault. Verify the current Wallet label before quoting a control.

## Recovery and authentication

| Concept ID | English | 한국어 | 简体中文 | What the person needs |
| --- | --- | --- | --- | --- |
| `secret_passphrase` | secret passphrase | 복구 문구 | 助记词 | The 24 English words recorded during backup. Give the count on first use. Keep the words themselves unchanged in every language. |
| `recovery_word` | word | 단어 | 单词 | One word at a stated position during backup, verification or recovery. Preserve its position. |
| `bip39_passphrase` | passphrase | 패스프레이즈 | 密码短语 | Optional BIP39 input in addition to the 24 words. A different value opens a different account. Rust applies NFKD normalization. Preserve case and spaces. Name BIP39 only to explain the standard. Avoid “extra word”, “25th word”, 비밀번호 and 密码. |
| `vault_pin` | PIN | PIN | PIN 码 | The six digits set for this vault. Say which vault or app when the context could suggest the phone or Wallet. |
| `password` | password | 비밀번호 | 密码 | The alternative to a vault PIN. Never use it for the optional BIP39 input. |
| `device_passcode` | phone passcode | 휴대폰 암호 | 手机锁屏密码 | The phone’s screen lock. Match the platform wording when directing someone to OS settings. |
| `biometrics` | biometrics | 생체 인식 | 生物识别 | Device authentication. Preserve a specific system name such as Face ID when shown by the device. |
| `auto_lock` | Auto-lock | 자동 잠금 | 自动锁定 | The vault lock setting. Distinguish locking from temporarily covering the screen. |
| `restore_vault` | restore a vault | 금고 복구 | 恢复保险库 | Restore from a backup. Accessing a passphrase account also requires the original BIP39 passphrase. |
| `remove_vault` | remove this vault from this phone | 이 휴대폰에서 금고 삭제 | 从这部手机移除此保险库 | Identify the local scope. Avoid “delete account” or language implying that funds are destroyed. |

**Disambiguation test.** If a screen asks for a “passphrase”, check the input. A numbered word grid uses `secret_passphrase`. A field for the optional account input uses `bip39_passphrase`. A local unlock prompt names PIN or password. Apply the same distinction to errors and spoken instructions. Never put a real credential in an example.

## Pairing and signing

| Concept ID | English | 한국어 | 简体中文 | Use and boundaries |
| --- | --- | --- | --- | --- |
| `connect_wallet` | Connect Vizor Wallet | Vizor Wallet 연결 | 连接 Vizor Wallet | Pair through QR codes. Avoid implying that the offline phone needs a network connection. |
| `account_qr` | account QR code | 계정 QR 코드 | 账户二维码 | Shown by Vizor Vault for Vizor Wallet to scan during pairing. Contains viewing information. |
| `receive_address` | receiving address | 받는 주소 | 收款地址 | Where funds can be received. Keep address text intact. Distinguish an address QR code from an account export. Open question: Vizor Wallet uses 받는 주소 and 收款地址 for the recipient’s address. |
| `check_address` | Check an address | 주소 확인 | 核对地址 | Check whether the address shown by Vizor Wallet belongs to the selected account. |
| `signing_request` | signing request | 서명 요청 | 签名请求 | Prepared by Vizor Wallet. Scan its QR code with Vizor Vault. |
| `unlock` | unlock | 잠금 해제 | 解锁 | Gain access to the vault. This alone does not authorize a payment. |
| `review` | review | 내용 확인 | 核对 | Compare the recipient, amount and fee with the intended payment. Avoid approval language here. |
| `recipient` | recipient | 받는 사람 | 收款方 | The destination party. Use “address” for the address itself. |
| `amount` | amount | 금액 | 金额 | Preserve the displayed value, precision and unit. Distinguish the recipient amount from the total. |
| `fee` | fee | 수수료 | 手续费 | The transaction fee. Keep it distinct from the amount received. |
| `memo` | memo | 메모 | 备注 | Translate the label only. Preserve the sender’s text. |
| `approve` | approve | 승인 | 批准 | Give consent to a specific request. Avoid using this for review or authentication. |
| `sign` | sign | 서명 | 签名 | Sign the reviewed request on Vizor Vault. Avoid 보내기 and 发送. |
| `slide_to_sign` | Slide to sign | 밀어서 서명 | 滑动签名 | Name both the gesture and its consequence. For assistive input, describe the available action. |
| `signing_response` | signing response | 서명 응답 | 签名响应 | Shown by Vizor Vault for Vizor Wallet to scan. Never claim the transaction has been sent at this point. |
| `broadcast` | broadcast transaction | 거래 전송 | 广播交易 | Vizor Wallet submits a transaction to the network. Submission and confirmation are separate events. |
| `withdraw` | withdraw | 출금 | 提取 | Move post-quantum funds back to this account’s other funds. Use the same words as Vizor Wallet, and only for this action. Avoid 인출. |
| `migration` | migration | 마이그레이션 | 迁移 | Move Orchard funds to Ironwood. Avoid 이전, which also means “previous”. The review title says Move to Ironwood: Ironwood로 이동, 转移到 Ironwood. |

## From a concept to a sentence

Write down the situation, actor, action and consequence first. Keep those facts constant while adapting word order, particles and tone. Use concise labels for controls and complete sentences for instructions.

| Situation | English | 한국어 | 简体中文 |
| --- | --- | --- | --- |
| Local creation button | Create a vault | 금고 만들기 | 创建保险库 |
| Restore from paper | Enter the 24 words of your secret passphrase in order. | 복구 문구의 단어 24개를 순서대로 입력해 주세요. | 请按顺序输入助记词中的 24 个单词。 |
| Optional account input | Keep your passphrase safe. You need it to recover this account. | 패스프레이즈를 안전하게 보관하세요. 이 계정을 복구할 때 필요해요. | 请妥善保管密码短语。恢复此账户时需要使用它。 |
| Review before signing | Check the recipient and amount before you sign. | 서명하기 전에 받는 사람과 금액을 확인해 주세요. | 签名前，请核对收款方和金额。 |
| Response on the offline phone | Scan this QR code with Vizor Wallet. | Vizor Wallet에서 이 QR 코드를 스캔해 주세요. | 请用 Vizor Wallet 扫描此二维码。 |

## Review and maintenance

1. Identify the concept in the actual flow. Internal identifiers such as `wallet` can refer to a local vault. Keep technical identifiers unchanged.
2. Update the glossary first. Record the concept ID, language, proposed term, reason and review status. Compare shared terms with Wallet’s `lib/l10n/glossary.yaml` (reference revision `67468fb97`). Record differences explicitly.
3. Have a native reviewer read the screen without the English source and describe the next action. For recovery and signing, check which secret, device and transaction stage they understood. Check spoken labels separately. Record approval per language and revisit it when the meaning changes.

**Historical references.** Vault `847d60f21` and Wallet `67468fb97` identify the terminology review snapshots. Wallet’s `lib/l10n/glossary.yaml` is in the separate Wallet repository.

**Current checkout.** Shipped text is in the [message catalogs](../app/lib/l10n/app_en.arb). See also the [design guidance](DESIGN.md), [security rules](SECURITY.md) and [QR transport](QR_TRANSPORT.md) for the revision you are editing.
