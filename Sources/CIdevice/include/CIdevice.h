#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Callback invoked with the 6-digit setup PIN when iOS connects to our local pairing server.
typedef void (*cidevice_host_pin_cb_t)(const char *pin, void *context);

/// Prepares a SideStore/AltStore-style on-device pairable host server (`_remotepairing-pairable-host._tcp`).
/// - `out_handle`: opaque handle to pass to `cidevice_host_accept_fd` / `cidevice_host_free`.
/// - `out_service_id`: malloc'd Bonjour service instance name (caller must free()).
/// - `out_txt_xml` / `out_txt_len`: malloc'd XML plist dict of Bonjour TXT records (caller must free()).
/// Returns 0 on success.
int cidevice_host_prepare(const char *name,
                          const char *model,
                          bool allows_pinless,
                          void **out_handle,
                          char **out_service_id,
                          uint8_t **out_txt_xml,
                          size_t *out_txt_len,
                          char *err_buf,
                          size_t err_buf_len);

/// Runs the RemotePairing server handshake on an accepted TCP client socket `client_fd`.
/// Calls `pin_cb` with the 6-digit code to enter in iOS Settings.
/// On success, writes malloc'd `.rppairing` plist bytes into `out_rp_bytes` / `out_rp_len` (caller must free()).
/// Returns 0 on success.
int cidevice_host_accept_fd(void *handle,
                            int32_t client_fd,
                            cidevice_host_pin_cb_t pin_cb,
                            void *pin_ctx,
                            uint8_t **out_rp_bytes,
                            size_t *out_rp_len,
                            char *err_buf,
                            size_t err_buf_len);

/// Frees a handle returned by `cidevice_host_prepare`.
void cidevice_host_free(void *handle);

/// Validates RPPairing plist bytes using `rp_pairing_file_from_bytes`.
/// Returns 0 if valid, non-zero otherwise.
int cidevice_validate_rppairing(const uint8_t *bytes,
                                size_t len,
                                char *err_buf,
                                size_t err_buf_len);

/// Verifies an imported `.rppairing` file by establishing a real RPPairing + RSD tunnel
/// to `host:port` (typically `10.7.0.1:<discovered_rppairing_port>` over LocalDevVPN).
/// Returns 0 on success.
int cidevice_test_rppairing_tunnel(const char *host,
                                   uint16_t port,
                                   const char *hostname,
                                   const uint8_t *rp_bytes,
                                   size_t rp_len,
                                   char *err_buf,
                                   size_t err_buf_len);

/// Connects over RPPairing tunnel, reads `UniqueDeviceID` via lockdownd (falling back to RSD UUID),
/// and returns it in `out_udid` (malloc'd, caller must free()). Returns 0 on success.
int cidevice_read_device_udid_rppairing(const char *host,
                                        uint16_t port,
                                        const char *hostname,
                                        const uint8_t *rp_bytes,
                                        size_t rp_len,
                                        char **out_udid,
                                        char *err_buf,
                                        size_t err_buf_len);

/// Connects over RPPairing tunnel, uploads `ipa_path` via AFC, and installs via `installation_proxy`.
/// Returns 0 on success.
int cidevice_install_ipa_rppairing(const char *host,
                                   uint16_t port,
                                   const char *hostname,
                                   const uint8_t *rp_bytes,
                                   size_t rp_len,
                                   const char *ipa_path,
                                   char *err_buf,
                                   size_t err_buf_len);

#ifdef __cplusplus
}
#endif
