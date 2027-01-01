/* tslint:disable */
/* eslint-disable */

export function build_key_upgrade_request_json(account_bytes: Uint8Array | number[], amount_zat: bigint): string;

export function build_nu9_payment_request_json(account_bytes: Uint8Array | number[], amount_zat: bigint, memo: string, hybrid: boolean): string;

export function build_orchard_request_json(account_bytes: Uint8Array | number[], amount_zat: bigint, memo: string, wrong_network: boolean): string;

export function build_quantum_request_json(account_bytes: Uint8Array | number[], amount_zat: bigint, memo: string): string;

export function derive_hybrid_address_from_account(account_bytes: Uint8Array | number[]): string;

export function derive_unified_address_from_account(input: Uint8Array | number[]): string;

export function verify_hwks_response_json(account_bytes: Uint8Array | number[], request_protobuf: Uint8Array | number[], response_protobuf: Uint8Array | number[], key_commitment_hex: string): string;

export function verify_round_response_json(request_protobuf: Uint8Array | number[], response_protobuf: Uint8Array | number[], expected_pq_pubkey_hex: string): string;

export type InitInput = RequestInfo | URL | Response | BufferSource | WebAssembly.Module;

export interface InitOutput {
    readonly memory: WebAssembly.Memory;
    readonly build_key_upgrade_request_json: (a: number, b: number, c: bigint) => [number, number, number, number];
    readonly build_nu9_payment_request_json: (a: number, b: number, c: bigint, d: number, e: number, f: number) => [number, number, number, number];
    readonly build_orchard_request_json: (a: number, b: number, c: bigint, d: number, e: number, f: number) => [number, number, number, number];
    readonly build_quantum_request_json: (a: number, b: number, c: bigint, d: number, e: number) => [number, number, number, number];
    readonly derive_hybrid_address_from_account: (a: number, b: number) => [number, number, number, number];
    readonly derive_unified_address_from_account: (a: number, b: number) => [number, number, number, number];
    readonly verify_hwks_response_json: (a: number, b: number, c: number, d: number, e: number, f: number, g: number, h: number) => [number, number, number, number];
    readonly verify_round_response_json: (a: number, b: number, c: number, d: number, e: number, f: number) => [number, number, number, number];
    readonly rustsecp256k1_v0_14_context_create: (a: number) => number;
    readonly rustsecp256k1_v0_14_context_destroy: (a: number) => void;
    readonly rustsecp256k1_v0_14_default_error_callback_fn: (a: number, b: number) => void;
    readonly rustsecp256k1_v0_14_default_illegal_callback_fn: (a: number, b: number) => void;
    readonly __wbindgen_exn_store: (a: number) => void;
    readonly __externref_table_alloc: () => number;
    readonly __wbindgen_externrefs: WebAssembly.Table;
    readonly __wbindgen_malloc: (a: number, b: number) => number;
    readonly __wbindgen_free: (a: number, b: number, c: number) => void;
    readonly __externref_table_dealloc: (a: number) => void;
    readonly __wbindgen_realloc: (a: number, b: number, c: number, d: number) => number;
    readonly __wbindgen_start: () => void;
}

export type SyncInitInput = BufferSource | WebAssembly.Module;

/**
 * Instantiates the given `module`, which can either be bytes or
 * a precompiled `WebAssembly.Module`.
 *
 * @param {{ module: SyncInitInput }} module - Passing `SyncInitInput` directly is deprecated.
 *
 * @returns {InitOutput}
 */
export function initSync(module: { module: SyncInitInput } | SyncInitInput): InitOutput;

/**
 * If `module_or_path` is {RequestInfo} or {URL}, makes a request and
 * for everything else, calls `WebAssembly.instantiate` directly.
 *
 * @param {{ module_or_path: InitInput | Promise<InitInput> }} module_or_path - Passing `InitInput` directly is deprecated.
 *
 * @returns {Promise<InitOutput>}
 */
export default function __wbg_init (module_or_path?: { module_or_path: InitInput | Promise<InitInput> } | InitInput | Promise<InitInput>): Promise<InitOutput>;
