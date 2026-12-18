package com.keplr.vizor.vault

internal fun walletAuthorizationDeadline(now: Long): Long =
    Math.addExact(now, VaultLimits.PROTECTED_ACTION_MS)

internal fun walletAuthorizationIsFresh(deadline: Long?, now: Long): Boolean =
    deadline != null && now < deadline

internal fun walletBiometricSettlementStatus(requested: String, deadline: Long?, now: Long): String =
    if (requested == "configured" && !walletAuthorizationIsFresh(deadline, now)) "cancelled"
    else requested
