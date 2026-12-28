#include "CZsign.h"
#include "common.h"
#include "archive.h"
#include "bundle.h"
#include "log.h"
#include "openssl.h"
#include <chrono>
#include <list>

static double since(chrono::steady_clock::time_point start) {
    return chrono::duration<double>(chrono::steady_clock::now() - start).count();
}

extern "C" int czsign_sign_with_options(const char *ipa, const char *folder, const char *p12, const char *password,
                                        const char *const *profiles, int profile_count, int keep_extensions,
                                        const char *bundle_id, const czsign_options *options,
                                        const char *output, void **plan,
                                        double *sign_seconds, double *pack_seconds) {
    *plan = nullptr;
    auto start = chrono::steady_clock::now();
    ZLog::SetLogLever(ZLog::E_NONE);
    // One profile per bundle (the app first, then any extensions kept); zsign gives each
    // bundle the profile whose application identifier ends with its bundle ID.
    // SHA-256 code directories only (the second flag), as Xcode makes for any recent iOS.
    list<ZSignAsset> assets;
    for (int i = 0; i < profile_count; i++) {
        assets.emplace_back();
        if (!assets.back().Init("", p12, profiles[i], "", password, false, true, false)) return -1;
    }
    if (assets.empty()) return -1;

    ZBundle bundle;
    bundle.m_bRemoveExtensions = !keep_extensions;
    string version;
    string displayName;
    vector<string> dylibs;
    vector<string> none;
    bool weakInject = false;
    if (options) {
        if (options->bundle_version) version = options->bundle_version;
        if (options->display_name) displayName = options->display_name;
        if (options->min_os_version) bundle.m_strMinVersion = options->min_os_version;
        if (options->dylibs && options->dylib_count > 0) {
            for (int i = 0; i < options->dylib_count; i++) {
                if (options->dylibs[i] && options->dylibs[i][0] != '\0') {
                    dylibs.emplace_back(options->dylibs[i]);
                }
            }
        }
        weakInject = options->weak_inject != 0;
        bundle.m_bInjectExtensions = options->inject_extensions != 0;
        bundle.m_bEnableDocuments = options->enable_documents != 0;
        bundle.m_bRemoveWatchApp = options->remove_watch_app != 0;
        bundle.m_bRemoveUISupportedDevices = options->remove_supported_devices != 0;
    }
    if (!bundle.SignFolder(&assets, folder, bundle_id, version, displayName, dylibs, none, true, weakInject, false, false)) return -2;

    size_t pos = bundle.m_strAppFolder.rfind("Payload");
    if (pos == string::npos || pos == 0) return -3;
    string base = bundle.m_strAppFolder.substr(0, pos - 1);
    *sign_seconds = since(start);
    start = chrono::steady_clock::now();
    int status = 0;
    *plan = Zip::Plan(base, ipa, status);
    bool packed = *plan || (status < 0 && Zip::ArchiveReusing(base, output, ipa));
    *pack_seconds = since(start);
    return packed ? 0 : -4;
}

extern "C" int czsign_sign(const char *ipa, const char *folder, const char *p12, const char *password,
                           const char *const *profiles, int profile_count, int keep_extensions,
                           const char *bundle_id, const char *output, void **plan,
                           double *sign_seconds, double *pack_seconds) {
    return czsign_sign_with_options(ipa, folder, p12, password, profiles, profile_count,
                                    keep_extensions, bundle_id, nullptr, output, plan,
                                    sign_seconds, pack_seconds);
}

extern "C" uint64_t czsign_plan_size(const void *plan) {
    return Zip::PlanSize((const ZipPlan *)plan);
}

extern "C" int64_t czsign_plan_read(const void *plan, uint64_t offset, void *buffer, size_t length) {
    return Zip::PlanRead((const ZipPlan *)plan, offset, buffer, length);
}

extern "C" void czsign_plan_free(void *plan) {
    Zip::PlanFree((ZipPlan *)plan);
}
