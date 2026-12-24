# Security model

Vizor Vault separates the phone that prepares a payment from the phone that authorizes it. This reduces the authority of a compromised online wallet. It still matters what you approve.

## What Vault checks

Vault treats Wallet and every scanned payload as untrusted. It parses the request, checks ownership where required and builds the review from the transaction itself. Approval applies to that exact request. Unsupported or incompletely verified requests are refused.

| Threat | Remaining risk and what to do |
| --- | --- |
| Wallet substitutes a recipient | A valid payment can still be malicious. Compare the full address and amount on Vault with independent instructions. |
| Wallet misreports a deposit | Vault has no chain view. [Verify the address](../guide/receive.md) offline and check settlement independently. |
| Someone scans the account QR | They can learn wallet activity. Pair privately and protect the online phone. |
| Someone takes the offline phone | Local encryption and attempt delays limit access. Physical custody and a strong credential still matter. |
| Someone copies the backup | They can restore the base vault elsewhere. The device PIN does not protect a paper backup. |

![Review payment with a higher than usual fee warning](../../public/screenshots/gallery-fee-light.png "This example flags a high fee. Check Total leaving before approving.")

## What you must trust

The initial installation, operating system, boot chain, system randomness, Vault code and review screen must be trustworthy. A compromised offline phone can lie or leak information. Vault cannot prevent coercion, an external camera or approval of the wrong transaction.

Read about the [offline boundary](offline.md) and [local protections](protection.md).
