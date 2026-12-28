#include "../../../crates/vizor-vault-mobile/include/vault_mobile.h"
#include <TargetConditionals.h>

#if DEBUG && TARGET_OS_SIMULATOR
// Linked only by the Debug/testable Simulator host, never by the device app.
uint32_t vault_test_reset_session_state(void);
uint32_t vault_test_reset_vault_storage(void);
uint32_t vault_test_fail_next_file_sync(void);
#endif
