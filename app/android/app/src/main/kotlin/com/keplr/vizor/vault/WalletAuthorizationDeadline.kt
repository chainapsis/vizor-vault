package com.keplr.vizor.vault

internal const val WALLET_AUTHORIZATION_TTL_MS = 120_000L

internal fun walletAuthorizationDeadline(now: Long): Long =
    Math.addExact(now, WALLET_AUTHORIZATION_TTL_MS)

internal fun walletAuthorizationIsFresh(deadline: Long?, now: Long): Boolean =
    deadline != null && now < deadline

internal fun walletBiometricSettlementStatus(requested: String, deadline: Long?, now: Long): String =
    if (requested == "configured" && !walletAuthorizationIsFresh(deadline, now)) "cancelled"
    else requested
