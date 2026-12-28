package com.keplr.vizor.vault

internal enum class VaultRetirementOutcome { REMOVED, CANCELLED }

internal fun Result<Unit>.retirementOutcome(): Result<VaultRetirementOutcome> = fold(
    { Result.success(VaultRetirementOutcome.REMOVED) },
    { failure ->
        if ((failure as? VaultFailure)?.code == VaultFailureCode.CANCELLED)
            Result.success(VaultRetirementOutcome.CANCELLED)
        else Result.failure(failure)
    },
)
