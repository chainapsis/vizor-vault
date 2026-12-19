package com.keplr.vizor.vault

/** One named field layout per Rust wallet command. Every packet carries all eight fields. */
internal object WalletPackets {
    private fun emptyFields(): Array<ByteArray> = Array(8) { ByteArray(0) }

    private fun packet(vararg fields: Pair<Int, ByteArray>): Array<ByteArray> = emptyFields().also { out ->
        for ((index, value) in fields) out[index] = value
    }

    fun generate(rootFact: Byte): Array<ByteArray> = packet(7 to byteArrayOf(rootFact))
    fun finishRoot(root: ByteArray): Array<ByteArray> = packet(0 to root)
    fun observe(rootFact: Byte): Array<ByteArray> = packet(7 to byteArrayOf(rootFact))
    fun rootRecord(record: ByteArray, storeId: ByteArray): Array<ByteArray> = packet(0 to record, 7 to storeId)
    fun readRootRecord(): Array<ByteArray> = emptyFields()
    fun hint(): Array<ByteArray> = emptyFields()
    fun capacity(): Array<ByteArray> = emptyFields()
    fun session(): Array<ByteArray> = emptyFields()
    fun presentationRead(): Array<ByteArray> = emptyFields()
    fun credentialBinding(): Array<ByteArray> = emptyFields()
    fun selectedSummary(session: ByteArray): Array<ByteArray> = packet(6 to session)
    fun selectedDisplayIdentity(session: ByteArray, generation: ByteArray): Array<ByteArray> =
        packet(6 to session, 7 to generation)
    fun networkBinding(token: ByteArray): Array<ByteArray> = packet(6 to token)
    fun lock(): Array<ByteArray> = emptyFields()
    fun additionBegin(): Array<ByteArray> = emptyFields()
    fun additionClaim(): Array<ByteArray> = emptyFields()
    fun renewAddition(attempt: ByteArray): Array<ByteArray> = packet(6 to attempt)
    fun validateRoot(root: ByteArray, clock: ByteArray): Array<ByteArray> =
        packet(0 to root, 5 to clock)
    fun reserveAction(root: ByteArray, clock: ByteArray, authorization: ByteArray, kind: ByteArray): Array<ByteArray> =
        packet(0 to root, 5 to clock, 6 to authorization, 7 to kind)
    fun reserveRead(root: ByteArray, intent: ByteArray, clock: ByteArray, session: ByteArray, purpose: Byte): Array<ByteArray> =
        packet(0 to root, 4 to intent, 5 to clock, 6 to session, 7 to byteArrayOf(purpose))
    fun probe(root: ByteArray, credential: ByteArray, clock: ByteArray, handle: ByteArray): Array<ByteArray> =
        packet(0 to root, 3 to credential, 5 to clock, 6 to handle)
    fun commit(token: ByteArray): Array<ByteArray> = packet(6 to token)
    fun acknowledge(handle: ByteArray): Array<ByteArray> = packet(6 to handle)
    fun cancel(token: ByteArray): Array<ByteArray> = packet(6 to token)
    fun selectedRead(root: ByteArray, networkToken: ByteArray): Array<ByteArray> =
        packet(0 to root, 6 to networkToken)
    fun authorizedRead(root: ByteArray, intent: ByteArray, grant: ByteArray): Array<ByteArray> =
        packet(0 to root, 4 to intent, 7 to grant)
    fun presentation(root: ByteArray, name: ByteArray, clock: ByteArray, session: ByteArray, avatar: Int): Array<ByteArray> =
        packet(0 to root, 4 to name, 5 to clock, 6 to session, 7 to byteArrayOf(avatar.toByte()))
    fun setupDraft(root: ByteArray, answers: ByteArray, draftToken: ByteArray, authorization: ByteArray, metadata: ByteArray): Array<ByteArray> =
        packet(0 to root, 3 to answers, 4 to draftToken, 6 to authorization, 7 to metadata)
}
