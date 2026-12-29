use std::{
    fs,
    path::PathBuf,
    time::{SystemTime, UNIX_EPOCH},
};
use vizor_vault_mobile::*;
use vizor_vault_protocol::NetworkId;

/// Only for provisioning the public fixture and driving the legacy CLI.
/// The desktop must supply user input for every subsequent authorization.
pub fn fixture_pin(_: u8) -> Result<zeroize::Zeroizing<[u8; 6]>> {
    Ok(zeroize::Zeroizing::new(*b"012345"))
}

pub type ReadPin<'a> = &'a mut dyn FnMut(u8) -> Result<zeroize::Zeroizing<[u8; 6]>>;

const VAULT_STORAGE_AREA_VAULT: u32 = 1;

pub type Result<T> = std::result::Result<T, VaultNativeStatus>;
pub fn check(status: VaultNativeStatus) -> Result<()> {
    if status == VaultNativeStatus::Ok {
        Ok(())
    } else {
        Err(status)
    }
}

pub struct Work(u64);
impl Work {
    pub fn start(kind: u32) -> Result<Self> {
        let id = vault_work_begin(kind);
        if id == 0 {
            return Err(VaultNativeStatus::Unavailable);
        }
        Ok(Self(id))
    }
    pub fn ticket(&self) -> u64 {
        self.0
    }
    pub fn phase(&self, phase: u32) -> Result<()> {
        check(vault_work_phase(self.0, phase))
    }
    pub fn end(mut self) -> Result<()> {
        let id = std::mem::take(&mut self.0);
        check(vault_work_end(id))
    }
}
impl Drop for Work {
    fn drop(&mut self) {
        if self.0 != 0 {
            vault_work_end(self.0);
        }
    }
}

// Keep native allocations with their original zeroizing deallocator.
pub struct Buffer(Option<VaultMobileBuffer>);
impl Buffer {
    /// # Safety
    /// Transfer a unique, unmodified mobile allocation (or its empty result).
    /// The allocation must be readable for raw.len bytes until vault_mobile_free.
    pub unsafe fn take(status: VaultNativeStatus, raw: VaultMobileBuffer) -> Result<Self> {
        let owner = Self(Some(raw));
        check(status)?;
        Ok(owner)
    }
    /// # Safety
    /// The response must be a fresh ABI result as required by Self::take.
    unsafe fn finish(r: VaultNativeFinishResult) -> Result<Self> {
        // SAFETY: Move the unique response directly into its owner.
        unsafe { Self::take(r.status, r.response) }
    }
    pub fn bytes(&self) -> &[u8] {
        let raw = self.0.as_ref().expect("live allocation");
        if raw.len == 0 || raw.data.is_null() {
            return &[];
        }
        // SAFETY: The ABI returns an owned initialized byte slice valid until Drop.
        unsafe { std::slice::from_raw_parts(raw.data, raw.len) }
    }
}
impl Drop for Buffer {
    fn drop(&mut self) {
        if let Some(raw) = self.0.take() {
            // SAFETY: Transfer the unchanged allocation back exactly once.
            unsafe { vault_mobile_free(raw) }
        }
    }
}

/// One private host directory for this process's synthetic vault files.
struct TempStorage {
    path: PathBuf,
}
impl TempStorage {
    fn install() -> Result<Self> {
        let mut nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |value| value.as_nanos());
        nonce ^= u128::from(std::process::id()) << 64;
        let path =
            std::env::temp_dir().join(format!("vault-simulator-{}-{nonce}", std::process::id()));
        let bytes = path.as_os_str().as_encoded_bytes();
        // SAFETY: The absolute path is live for this call and the host passes no
        // platform protection callback.
        check(unsafe {
            vault_storage_install(
                VAULT_STORAGE_AREA_VAULT,
                bytes.as_ptr(),
                bytes.len(),
                std::ptr::null(),
            )
        })?;
        Ok(Self { path })
    }
}
impl Drop for TempStorage {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

const INVALID: VaultNativeStatus = VaultNativeStatus::InvalidInput;
struct Reply {
    data: Buffer,
    fields: [std::ops::Range<usize>; 3],
}
impl Reply {
    fn token(&self) -> &[u8] {
        &self.data.bytes()[12..44]
    }
    fn extra(&self) -> &[u8] {
        &self.data.bytes()[self.fields[2].clone()]
    }
    fn acknowledge(&self) -> Result<Self> {
        let committed = call(33, [&[], &[], &[], &[], &[], &[], self.token(), &[]])?;
        if committed.extra().len() != 1 || !matches!(committed.extra()[0], 0 | 1) {
            return Err(INVALID);
        }
        call(4, [&[], &[], &[], &[], &[], &[], self.token(), &[]])
    }
}

fn call(command: u32, fields: [&[u8]; 8]) -> Result<Reply> {
    let size = 32 + fields.iter().map(|f| f.len()).sum::<usize>();
    if size > 4096 {
        return Err(INVALID);
    }
    let mut packet = zeroize::Zeroizing::new(Vec::with_capacity(size));
    for field in fields {
        packet.extend_from_slice(&(field.len() as u32).to_be_bytes());
        packet.extend_from_slice(field);
    }
    // SAFETY: The immutable packet has exactly size initialized bytes, at most 4096.
    // Transfer the freshly returned allocation once, including on error.
    let data = unsafe { Buffer::finish(vault_wallet_call(command, packet.as_ptr(), size)) }?;
    let bytes = data.bytes();
    let number = |at: usize| -> Result<u32> {
        Ok(u32::from_be_bytes(
            bytes
                .get(at..at + 4)
                .ok_or(INVALID)?
                .try_into()
                .map_err(|_| INVALID)?,
        ))
    };
    let expected = if matches!(command, 3 | 12 | 14) { 7 } else { 0 };
    if number(0)? != expected {
        return Err(VaultNativeStatus::InvalidLease);
    }
    let mut pos = 44;
    let mut fields = std::array::from_fn(|_| 0..0);
    for range in &mut fields {
        let len = number(pos)? as usize;
        pos += 4;
        *range = pos..pos + len;
        pos += len;
        if pos > bytes.len() {
            return Err(INVALID);
        }
    }
    if pos != bytes.len() {
        return Err(INVALID);
    }
    Ok(Reply { data, fields })
}

// One synthetic installation. Only a compiled public BIP39 test vector is accepted.
pub struct Wallet {
    root: Reply,
    _storage: TempStorage,
}
impl Wallet {
    pub fn hidden(&self, extra: &'static str) -> Result<()> {
        let start = vault_passphrase_context_begin();
        check(start.status)?;
        // SAFETY: Both inputs borrow the same immutable public vector for the call.
        check(unsafe {
            vault_passphrase_context_submit(
                start.context.clone(),
                extra.as_ptr(),
                extra.len(),
                extra.as_ptr(),
                extra.len(),
            )
        })?;
        let read = self.read_selected(&start.context)?;
        // SAFETY: Keep the native read live and immutable until prepare returns.
        check(unsafe {
            vault_custody_passphrase_context_prepare(
                start.context.clone(),
                read.extra().as_ptr(),
                read.extra().len(),
            )
        })?;
        drop(read);
        check(vault_passphrase_context_commit(start.context))
    }
    fn read_selected(&self, token: &VaultNativeToken) -> Result<Reply> {
        call(
            5,
            [
                self.root.extra(),
                &[],
                &[],
                &[],
                &[],
                &[],
                &token.bytes,
                &[],
            ],
        )
    }
    fn authorize(&mut self, kind: u8, intent: &[u8], pin: ReadPin<'_>) -> Result<Reply> {
        let session = call(15, [&[]; 8])?;
        self.credential(kind, intent, session.extra(), pin)
    }
    fn protected_read(
        &mut self,
        purpose: u8,
        operation: &[u8; 32],
        pin: ReadPin<'_>,
    ) -> Result<Reply> {
        let mut intent = zeroize::Zeroizing::new([0u8; 33]);
        intent[0] = purpose;
        intent[1..].copy_from_slice(operation);
        let grant = self.authorize(7, &intent[..], pin)?;
        call(
            5,
            [
                self.root.extra(),
                &[],
                &[],
                &[],
                &intent[..],
                &[],
                &[],
                grant.token(),
            ],
        )
    }
    pub fn finish(
        &mut self,
        lease: VaultNativeToken,
        pin: ReadPin<'_>,
    ) -> Result<VaultRoundResponseHandle> {
        let read = self.protected_read(3, &lease.bytes, pin)?;
        // SAFETY: The lease's fresh protected record stays readable for this call only.
        let signed = unsafe {
            vault_custody_round_finish(
                lease,
                read.extra().as_ptr(),
                read.extra().len(),
                crate::device::now_ms(),
            )
        };
        check(signed.status)?;
        Ok(signed.response)
    }
    pub fn account(&mut self, pin: ReadPin<'_>) -> Result<Buffer> {
        // SAFETY: This fixed synthetic operation id is readable for all 32 bytes.
        let export = unsafe { vault_custody_export_begin(1, [0x61; 32].as_ptr(), 32) };
        check(export.status)?;
        self.authorize(8, &export.lease.bytes, pin)?;
        // SAFETY: Transfer the freshly returned allocation once.
        unsafe { Buffer::finish(vault_custody_export_finish(export.lease)) }
    }
    // Match the mobile identity lookup. Bind the short id, name and avatar
    // to both the selected wallet session and the current viewing generation.
    pub fn display_identity(&self) -> Result<serde_json::Value> {
        let snapshot = vault_session_snapshot(0);
        check(snapshot.status)?;
        if snapshot.selection != 2
            || snapshot.kind != 1
            || snapshot.hidden != 0
            || snapshot.fault != 0
            || snapshot.flags & 3 != 0
            || snapshot.generation == 0
        {
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        let profile = call(11, [&[]; 8])?;
        let profile: &[u8; 149] = profile.extra().try_into().map_err(|_| INVALID)?;
        let size = usize::from(u16::from_be_bytes([profile[0], profile[1]]));
        if size > 128 || profile[130] > 15 {
            return Err(INVALID);
        }
        let saved_name = std::str::from_utf8(&profile[2..2 + size]).map_err(|_| INVALID)?;
        let id = &profile[141..];
        let identity = call(
            27,
            [
                &[],
                &[],
                &[],
                &[],
                &[],
                &[],
                id,
                &snapshot.generation.to_le_bytes(),
            ],
        )?;
        let (header, name) = identity.extra().split_first_chunk::<10>().ok_or(INVALID)?;
        let short_id = std::str::from_utf8(&header[..9]).map_err(|_| INVALID)?;
        let name = std::str::from_utf8(name).map_err(|_| INVALID)?;
        // SAFETY: Take the owned UTF-8 display metadata once.
        let upgrade = unsafe {
            Buffer::take(
                VaultNativeStatus::Ok,
                vault_supported_network_upgrade_name(),
            )
        }?;
        let upgrade = std::str::from_utf8(upgrade.bytes()).map_err(|_| INVALID)?;
        Ok(serde_json::json!({
            "upgrade":upgrade,
            "session":hex::encode(id), "revision":snapshot.revision,
            "generation":snapshot.generation.to_string(),
            "shortId":short_id, "avatar":header[9], "name":name,
            "savedName":saved_name, "savedAvatar":profile[130],
        }))
    }

    // The mobile document remains authoritative for both the Settings profile
    // and the label that appears in account exports. The supplied selection is
    // checked by the mobile wallet action before any write is prepared.
    pub fn update_profile(&self, edit: &[u8]) -> Result<()> {
        let (session, fields) = edit.split_first_chunk::<8>().ok_or(INVALID)?;
        let (avatar, name) = fields.split_first().ok_or(INVALID)?;
        if *avatar > 15 {
            return Err(INVALID);
        }
        let mut clock = [0; 24];
        clock[..16].fill(1);
        call(
            12,
            [
                self.root.extra(),
                &[],
                &[],
                &[],
                name,
                &clock,
                session,
                &[*avatar],
            ],
        )?
        .acknowledge()?;
        Ok(())
    }

    pub fn receive(&self) -> Result<Buffer> {
        // Kind 2 discloses the current Orchard and prepared PQ receive displays.
        // SAFETY: The public display intent is readable for this call.
        let export = unsafe { vault_custody_export_begin(2, [0x62; 32].as_ptr(), 32) };
        check(export.status)?;
        // SAFETY: Take ownership of the freshly returned packed display once.
        unsafe { Buffer::finish(vault_custody_export_finish(export.lease)) }
    }
    pub fn display(&mut self, pq: bool, pin: ReadPin<'_>) -> Result<Buffer> {
        if pq {
            let read = self.protected_read(6, &[42; 32], pin)?;
            // SAFETY: The purpose-6 read owns these bytes until the reveal returns.
            // Transfer the resulting allocation once to the buffer owner.
            return unsafe {
                Buffer::finish(vault_custody_pq_account_qr(
                    read.extra().as_ptr(),
                    read.extra().len(),
                ))
            };
        }
        let account = self.account(pin)?;
        // SAFETY: The immutable export allocation lives through rendering.
        let shown = unsafe {
            vault_custody_render_account(account.bytes().as_ptr(), account.bytes().len())
        };
        // SAFETY: Move the unmodified mobile allocation into its sole owner.
        unsafe { Buffer::take(shown.status, shown.display) }
    }

    pub fn open(network: NetworkId, pin: ReadPin<'_>) -> Result<Self> {
        let storage = TempStorage::install()?;
        let setup = Work::start(VAULT_WORK_SETUP)?;
        let mut words = zeroize::Zeroizing::new([0u8; 48]);
        words[47] = 102;
        // SAFETY: 24 big-endian dictionary indices remain immutable for restore.
        let draft = unsafe { vault_custody_restore(words.as_ptr(), words.len()) };
        drop(words);
        check(draft.status)?;
        let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])?;
        call(1, [root.extra(), &[], &[], &[], &[], &[], &[], &[]])?;
        let mut wallet = Self {
            root,
            _storage: storage,
        };
        let addition = wallet.credential(6, &[], &[], &mut fixture_pin)?;
        let staged = call(
            14,
            [
                wallet.root.extra(),
                &[],
                &[],
                &[],
                &draft.lease.bytes,
                &[],
                addition.token(),
                b"\x022026-12",
            ],
        )?;
        staged.acknowledge()?;

        // Committing the selected document already installs viewing. As in
        // install_viewing_for_test, do not install again when it is ready.
        check(vault_viewing_status())?;
        setup.end()?;
        if vault_signer_network() != network as u32 {
            wallet.switch_network(network, pin)?;
        }
        Ok(wallet)
    }
    fn credential(
        &mut self,
        kind: u8,
        intent: &[u8],
        session: &[u8],
        pin: ReadPin<'_>,
    ) -> Result<Reply> {
        let work = Work::start(VAULT_WORK_CREDENTIAL)?;
        work.phase(VAULT_WORK_PHASE_PRIVATE)?;
        let mut clock = [0; 24];
        clock[..16].fill(1);
        let root = self.root.extra();
        let reserved = call(2, [root, &[], &[], &[], intent, &clock, session, &[kind]])?;
        // Start input only for a live native credential reservation. The
        // desktop reads at this boundary, never from an automatic test grant.
        let digits = pin(kind)?;
        let prepared = call(
            3,
            [
                root,
                &[],
                &[],
                &digits[..],
                &[],
                &clock,
                reserved.token(),
                &[],
            ],
        )?;
        drop(digits);
        let ack = prepared.acknowledge()?;
        work.end()?;
        Ok(ack)
    }
    pub fn switch_network(&mut self, target: NetworkId, pin: ReadPin<'_>) -> Result<()> {
        let binding = call(13, [&[]; 8])?;
        let generation = binding.extra();
        if generation.len() != 32 {
            return Err(INVALID);
        }
        // SAFETY: The exact generation is held by binding across all ABI calls.
        check(unsafe { vault_network_bind_current(generation.as_ptr(), generation.len()) })?;
        let authorization = if target == NetworkId::Testnet {
            // SAFETY: Same bound generation, still held by binding.
            let challenge =
                unsafe { vault_network_authorization_begin(generation.as_ptr(), generation.len()) };
            check(challenge.status)?;
            self.authorize(9, &challenge.token.bytes, pin)?;
            Some(challenge.token)
        } else {
            None
        };
        let (auth, len) = authorization
            .as_ref()
            .map_or((std::ptr::null(), 0), |token| {
                (token.bytes.as_ptr(), token.bytes.len())
            });
        // SAFETY: The ABI requires null/zero for Mainnet and a live proof for Testnet.
        let pending = unsafe {
            vault_network_switch_begin(
                target as u32,
                generation.as_ptr(),
                generation.len(),
                auth,
                len,
            )
        };
        check(pending.status)?;
        let commit = || {
            match pending.requires_read {
                0 => {} // Rust retained the identity for this custody generation.
                1 => {
                    let read = self.read_selected(&pending.token)?;
                    // SAFETY: The protected record remains live until prepare returns.
                    check(unsafe {
                        vault_network_switch_prepare(
                            pending.token.clone(),
                            read.extra().as_ptr(),
                            read.extra().len(),
                        )
                    })?;
                }
                _ => return Err(INVALID),
            }
            check(vault_network_switch_commit(pending.token.clone()))
        };
        if let Err(status) = commit() {
            vault_network_switch_cancel(pending.token);
            return Err(status);
        }
        check(vault_viewing_status())?;
        if vault_signer_network() != target as u32 {
            return Err(VaultNativeStatus::NetworkMismatch);
        }
        Ok(())
    }
}
