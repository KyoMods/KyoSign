#include "CIdevice.h"
#include "idevice.h"

#include <arpa/inet.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

static void copy_err(struct IdeviceFfiError *err, char *buf, size_t buf_len) {
    if (!buf || buf_len == 0) return;
    if (err && err->message) {
        snprintf(buf, buf_len, "%s (code %d/%d)", err->message, err->code, err->sub_code);
    } else if (err) {
        snprintf(buf, buf_len, "idevice error %d/%d", err->code, err->sub_code);
    } else {
        buf[0] = '\0';
    }
}

static int resolve_sockaddr(const char *host, uint16_t port, struct sockaddr_storage *out, idevice_socklen_t *out_len) {
    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%u", (unsigned)port);
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = NULL;
    if (getaddrinfo(host, port_str, &hints, &res) != 0 || !res) {
        return -1;
    }
    memcpy(out, res->ai_addr, res->ai_addrlen);
    *out_len = (idevice_socklen_t)res->ai_addrlen;
    freeaddrinfo(res);
    return 0;
}

int cidevice_host_prepare(const char *name,
                          const char *model,
                          bool allows_pinless,
                          void **out_handle,
                          char **out_service_id,
                          uint8_t **out_txt_xml,
                          size_t *out_txt_len,
                          char *err_buf,
                          size_t err_buf_len) {
    if (out_handle) *out_handle = NULL;
    if (out_service_id) *out_service_id = NULL;
    if (out_txt_xml) *out_txt_xml = NULL;
    if (out_txt_len) *out_txt_len = 0;
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';

    if (!name || !out_handle || !out_service_id || !out_txt_xml || !out_txt_len) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Invalid host prepare arguments.");
        return -1;
    }

    struct PairableHostHandle *handle = NULL;
    char *service_id = NULL;
    uint8_t *txt_data = NULL;
    uintptr_t txt_len = 0;
    uint8_t host_alt_irk[16];

    struct IdeviceFfiError *err = pairable_host_prepare(
        name,
        model ? model : "Mac17,7",
        allows_pinless,
        &handle,
        &service_id,
        &txt_data,
        &txt_len,
        host_alt_irk
    );
    if (err || !handle || !service_id || !txt_data || txt_len == 0) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (handle) pairable_host_free(handle);
        if (service_id) idevice_string_free(service_id);
        if (txt_data) idevice_data_free(txt_data, txt_len);
        return -2;
    }

    char *id_copy = strdup(service_id);
    idevice_string_free(service_id);

    uint8_t *txt_copy = (uint8_t *)malloc(txt_len);
    if (!id_copy || !txt_copy) {
        free(id_copy);
        free(txt_copy);
        idevice_data_free(txt_data, txt_len);
        pairable_host_free(handle);
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Out of memory.");
        return -3;
    }
    memcpy(txt_copy, txt_data, txt_len);
    idevice_data_free(txt_data, txt_len);

    *out_handle = (void *)handle;
    *out_service_id = id_copy;
    *out_txt_xml = txt_copy;
    *out_txt_len = (size_t)txt_len;
    return 0;
}

int cidevice_host_accept_fd(void *handle,
                            int32_t client_fd,
                            cidevice_host_pin_cb_t pin_cb,
                            void *pin_ctx,
                            uint8_t **out_rp_bytes,
                            size_t *out_rp_len,
                            char *err_buf,
                            size_t err_buf_len) {
    if (out_rp_bytes) *out_rp_bytes = NULL;
    if (out_rp_len) *out_rp_len = 0;
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';

    if (!handle || client_fd < 0 || !out_rp_bytes || !out_rp_len) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Invalid host accept arguments.");
        return -1;
    }

    struct RpPairingPeerDeviceC *peer = NULL;
    struct RpPairingFileHandle *pf = NULL;
    struct IdeviceFfiError *err = pairable_host_accept_fd(
        (struct PairableHostHandle *)handle,
        client_fd,
        pin_cb,
        pin_ctx,
        &peer,
        &pf
    );
    if (peer) rppairing_peer_device_free(peer);
    if (err || !pf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (pf) rp_pairing_file_free(pf);
        return -2;
    }

    uint8_t *raw = NULL;
    uintptr_t raw_len = 0;
    err = rp_pairing_file_to_bytes(pf, &raw, &raw_len);
    rp_pairing_file_free(pf);
    if (err || !raw || raw_len == 0) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (raw) idevice_data_free(raw, raw_len);
        return -3;
    }

    uint8_t *copy = (uint8_t *)malloc(raw_len);
    if (!copy) {
        idevice_data_free(raw, raw_len);
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Out of memory.");
        return -4;
    }
    memcpy(copy, raw, raw_len);
    idevice_data_free(raw, raw_len);
    *out_rp_bytes = copy;
    *out_rp_len = (size_t)raw_len;
    return 0;
}

void cidevice_host_free(void *handle) {
    if (handle) pairable_host_free((struct PairableHostHandle *)handle);
}

int cidevice_validate_rppairing(const uint8_t *bytes,
                                size_t len,
                                char *err_buf,
                                size_t err_buf_len) {
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    if (!bytes || len == 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Empty pairing file.");
        return -1;
    }
    struct RpPairingFileHandle *pf = NULL;
    struct IdeviceFfiError *err = rp_pairing_file_from_bytes(bytes, len, &pf);
    if (err || !pf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (pf) rp_pairing_file_free(pf);
        return -2;
    }
    rp_pairing_file_free(pf);
    return 0;
}

int cidevice_test_rppairing_tunnel(const char *host,
                                   uint16_t port,
                                   const char *hostname,
                                   const uint8_t *rp_bytes,
                                   size_t rp_len,
                                   char *err_buf,
                                   size_t err_buf_len) {
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    if (!host || !hostname || !rp_bytes || rp_len == 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Missing host or pairing file.");
        return -1;
    }

    struct sockaddr_storage addr;
    idevice_socklen_t addr_len = 0;
    if (resolve_sockaddr(host, port, &addr, &addr_len) != 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Failed to resolve %s:%u.", host, (unsigned)port);
        return -2;
    }

    struct RpPairingFileHandle *pf = NULL;
    struct IdeviceFfiError *err = rp_pairing_file_from_bytes(rp_bytes, rp_len, &pf);
    if (err || !pf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        return -3;
    }

    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    err = tunnel_create_rppairing(
        (const idevice_sockaddr *)&addr,
        addr_len,
        hostname,
        pf,
        NULL,
        NULL,
        &adapter,
        &handshake
    );
    rp_pairing_file_free(pf);
    if (adapter) adapter_free(adapter);
    if (handshake) rsd_handshake_free(handshake);
    if (err) {
        copy_err(err, err_buf, err_buf_len);
        idevice_error_free(err);
        return -4;
    }
    return 0;
}

int cidevice_read_device_udid_rppairing(const char *host,
                                        uint16_t port,
                                        const char *hostname,
                                        const uint8_t *rp_bytes,
                                        size_t rp_len,
                                        char **out_udid,
                                        char *err_buf,
                                        size_t err_buf_len) {
    if (out_udid) *out_udid = NULL;
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    if (!host || !hostname || !rp_bytes || rp_len == 0 || !out_udid) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Invalid UDID arguments.");
        return -1;
    }

    struct sockaddr_storage addr;
    idevice_socklen_t addr_len = 0;
    if (resolve_sockaddr(host, port, &addr, &addr_len) != 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Failed to resolve %s:%u.", host, (unsigned)port);
        return -2;
    }

    struct RpPairingFileHandle *pf = NULL;
    struct IdeviceFfiError *err = rp_pairing_file_from_bytes(rp_bytes, rp_len, &pf);
    if (err || !pf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        return -3;
    }

    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    err = tunnel_create_rppairing(
        (const idevice_sockaddr *)&addr,
        addr_len,
        hostname,
        pf,
        NULL,
        NULL,
        &adapter,
        &handshake
    );
    rp_pairing_file_free(pf);
    if (err || !adapter || !handshake) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (adapter) adapter_free(adapter);
        if (handshake) rsd_handshake_free(handshake);
        return -4;
    }

    int rc = -5;
    struct LockdowndClientHandle *ld = NULL;
    err = lockdownd_connect_rsd(adapter, handshake, &ld);
    if (!err && ld) {
        plist_t val = NULL;
        struct IdeviceFfiError *verr = lockdownd_get_value(ld, "UniqueDeviceID", NULL, &val);
        if (!verr && val) {
            char *udid_str = NULL;
            plist_get_string_val(val, &udid_str);
            if (udid_str && udid_str[0] != '\0') {
                *out_udid = strdup(udid_str);
                rc = *out_udid ? 0 : -6;
            }
            if (udid_str) plist_mem_free(udid_str);
            plist_free(val);
        } else if (verr) {
            copy_err(verr, err_buf, err_buf_len);
            idevice_error_free(verr);
        }
        lockdownd_client_free(ld);
    } else if (err) {
        copy_err(err, err_buf, err_buf_len);
        idevice_error_free(err);
    }

    if (rc != 0) {
        char *uuid = NULL;
        struct IdeviceFfiError *uerr = rsd_get_uuid(handshake, &uuid);
        if (!uerr && uuid && uuid[0] != '\0') {
            *out_udid = strdup(uuid);
            rc = *out_udid ? 0 : -6;
            if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
        }
        if (uuid) idevice_string_free(uuid);
        if (uerr) idevice_error_free(uerr);
    }

    adapter_free(adapter);
    rsd_handshake_free(handshake);
    return rc;
}

int cidevice_install_ipa_rppairing(const char *host,
                                   uint16_t port,
                                   const char *hostname,
                                   const uint8_t *rp_bytes,
                                   size_t rp_len,
                                   const char *ipa_path,
                                   char *err_buf,
                                   size_t err_buf_len) {
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    if (!host || !hostname || !rp_bytes || rp_len == 0 || !ipa_path) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Invalid install arguments.");
        return -1;
    }

    struct sockaddr_storage addr;
    idevice_socklen_t addr_len = 0;
    if (resolve_sockaddr(host, port, &addr, &addr_len) != 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Failed to resolve %s:%u.", host, (unsigned)port);
        return -2;
    }

    struct RpPairingFileHandle *pf = NULL;
    struct IdeviceFfiError *err = rp_pairing_file_from_bytes(rp_bytes, rp_len, &pf);
    if (err || !pf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        return -3;
    }

    struct AdapterHandle *adapter = NULL;
    struct RsdHandshakeHandle *handshake = NULL;
    err = tunnel_create_rppairing(
        (const idevice_sockaddr *)&addr,
        addr_len,
        hostname,
        pf,
        NULL,
        NULL,
        &adapter,
        &handshake
    );
    rp_pairing_file_free(pf);
    if (err || !adapter || !handshake) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        if (adapter) adapter_free(adapter);
        if (handshake) rsd_handshake_free(handshake);
        return -4;
    }

    int rc = 0;
    struct AfcClientHandle *afc = NULL;
    struct AfcFileHandle *afcf = NULL;
    struct InstallationProxyClientHandle *inst = NULL;
    FILE *fp = NULL;

    err = afc_client_connect_rsd(adapter, handshake, &afc);
    if (err || !afc) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        rc = -5;
        goto cleanup;
    }

    err = afc_make_directory(afc, "PublicStaging");
    if (err) idevice_error_free(err);

    const char *remote_path = "PublicStaging/kyosign-install.ipa";
    err = afc_file_open(afc, remote_path, AfcWrOnly, &afcf);
    if (err || !afcf) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        rc = -6;
        goto cleanup;
    }

    fp = fopen(ipa_path, "rb");
    if (!fp) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, err_buf_len, "Cannot open IPA file.");
        rc = -7;
        goto cleanup;
    }

    uint8_t chunk[262144];
    size_t nread;
    while ((nread = fread(chunk, 1, sizeof(chunk), fp)) > 0) {
        err = afc_file_write(afcf, chunk, nread);
        if (err) {
            copy_err(err, err_buf, err_buf_len);
            idevice_error_free(err);
            rc = -8;
            goto cleanup;
        }
    }
    fclose(fp);
    fp = NULL;
    afc_file_close(afcf);
    afcf = NULL;
    afc_client_free(afc);
    afc = NULL;

    err = installation_proxy_connect_rsd(adapter, handshake, &inst);
    if (err || !inst) {
        copy_err(err, err_buf, err_buf_len);
        if (err) idevice_error_free(err);
        rc = -9;
        goto cleanup;
    }

    err = installation_proxy_install(inst, remote_path, NULL);
    if (err) {
        copy_err(err, err_buf, err_buf_len);
        idevice_error_free(err);
        rc = -10;
        goto cleanup;
    }

cleanup:
    if (fp) fclose(fp);
    if (afcf) afc_file_close(afcf);
    if (afc) afc_client_free(afc);
    if (inst) installation_proxy_client_free(inst);
    if (adapter) adapter_free(adapter);
    if (handshake) rsd_handshake_free(handshake);
    return rc;
}
