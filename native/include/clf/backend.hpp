#pragma once
#include "ports.hpp"
#include <chrono>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <stop_token>
#include <functional>
#include <string_view>

namespace clf {
using Diagnostic = std::function<void(std::string_view)>;
struct CodexDiagnostics {
    std::uint64_t pending_rpc_requests{}, turn_states{}, active_turns{}, pending_turn_starts{};
    std::uint64_t maintenance_queue_entries{}, prepared_threads{};
    std::uint64_t cache_entries{}, cache_utf16_bytes{};
    std::uint64_t line_buffer_bytes{}, max_line_buffer_bytes{};
};
class CodexClient final : public IBackend {
public:
    explicit CodexClient(Diagnostic diagnostic = {});
#ifdef CLF_TESTING
    CodexClient(std::wstring executable_override, std::wstring application_directory_override,
        Diagnostic diagnostic = {});
#endif
    ~CodexClient();
    CodexClient(const CodexClient&) = delete;
    void warm_up(std::stop_token stop = {}) override;
    Correction correct(const std::wstring& text, std::stop_token stop = {}) override;
    Correction prepare(const std::wstring& text, std::stop_token stop = {}) override;
    void connect(std::stop_token stop = {}) override;
    Correction test_connection(std::stop_token stop = {}) override;
    // ordinaryUsageAllowed from account/rateLimits/read; nullopt when unknown.
    std::optional<bool> usage_allowed(std::stop_token stop = {});
    std::string profile() const;
    CodexDiagnostics diagnostics() const;
    void close();
private:
    struct Impl; std::unique_ptr<Impl> impl_;
};
// Claude Haiku through the signed-in Claude Code CLI (claude.ai subscription).
// Active only when claude.exe is installed; otherwise every call fails.
class ClaudeClient final : public IBackend {
public:
    ClaudeClient();
    ~ClaudeClient();
    ClaudeClient(const ClaudeClient&) = delete;
    bool available() const;
    // Keeps one started CLI process waiting for the next request.
    void set_standby(bool enabled);
    void warm_up(std::stop_token stop = {}) override;
    Correction correct(const std::wstring& text, std::stop_token stop = {}) override;
    Correction prepare(const std::wstring& text, std::stop_token stop = {}) override;
    void connect(std::stop_token stop = {}) override;
    Correction test_connection(std::stop_token stop = {}) override;
private:
    struct Impl; std::unique_ptr<Impl> impl_;
};
struct FallbackHooks {
    // The primary's own verdict whether its usage limit allows requests again.
    std::function<std::optional<bool>(std::stop_token)> usage_allowed;
    // Called with true when the usage limit is reached and false when it is lifted.
    std::function<void(bool)> standby;
    std::chrono::milliseconds recheck_interval{std::chrono::minutes(5)};
};
// Corrects with the primary backend and retries a failed correction once with
// the backup. While the primary reports its usage limit ("CodexUsageLimit"),
// corrections go straight to the backup until the primary allows usage again.
// When the backup fails as well, the primary error is reported.
class FallbackBackend final : public IBackend {
public:
    FallbackBackend(IBackend& primary, IBackend& backup, FallbackHooks hooks = {});
    ~FallbackBackend();
    bool usage_limited() const;
    void warm_up(std::stop_token stop = {}) override;
    Correction correct(const std::wstring& text, std::stop_token stop = {}) override;
    Correction prepare(const std::wstring& text, std::stop_token stop = {}) override;
    void connect(std::stop_token stop = {}) override;
    Correction test_connection(std::stop_token stop = {}) override;
private:
    void set_limited(bool limited);
    void schedule_recovery_check();
    IBackend& primary_;
    IBackend& backup_;
    FallbackHooks hooks_;
    mutable std::mutex mutex_;
    bool limited_{};
    bool checking_{};
    std::chrono::steady_clock::time_point last_check_{};
    std::jthread checker_;
};
std::wstring application_directory();
Settings parse_settings_json(std::string_view json_bytes);
Settings load_settings();
void save_settings(const Settings& settings);
void set_autostart(bool enabled);
bool autostart_enabled();
}
