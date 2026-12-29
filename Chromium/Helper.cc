// The CEF sandbox must start before loading the Chromium framework in helpers.
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

#include <map>
#include <string>

// Popup-only compatibility for Alloy: its WebContents has a Chromium tab ID,
// but it isn't a member of the separate Views window hosting the popup.
// Never pass a page URL or title here. tabs.get runs in the requesting
// extension's own context so Chromium still applies its permission checks.
namespace {
class PopupRenderer final : public CefApp, public CefRenderProcessHandler {
    struct Target {
        std::string url;
        int tab;
    };
    std::map<int, Target> popups_;
public:
    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

    void OnBrowserCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra) override {
        if (!extra || !extra->HasKey("popupURL")) return;
        auto url = extra->GetString("popupURL").ToString();
        int tab = extra->HasKey("popupTab") ? extra->GetInt("popupTab") : 0;
        if (url.starts_with("chrome-extension://"))
            popups_[browser->GetIdentifier()] = {url, tab};
    }

    void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override {
        popups_.erase(browser->GetIdentifier());
    }

    void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                          CefRefPtr<CefV8Context> context) override {
        auto it = popups_.find(browser->GetIdentifier());
        if (it == popups_.end() || !frame->IsMain() || frame->GetURL() != it->second.url) return;
        const std::string script = R"JS(
            ((id) => {
                // CEF creates the context before Chrome installs extension
                // bindings. Wait for the root element, not for popup scripts.
                const start = new MutationObserver(() => {
                    if (!document.documentElement) return;
                    start.disconnect();
                    if (location.protocol !== 'chrome-extension:' || globalThis.chrome?.runtime?.id !== location.hostname) return;
                    const tabs = chrome.tabs;
                    if (!tabs) return;
                    // Chrome action popups have no containing tab. Exposing the
                    // Views host here makes extensions switch to full-tab layouts.
                    tabs.getCurrent = function(callback) {
                        if (typeof callback !== 'function') return Promise.resolve();
                        queueMicrotask(() => callback(undefined));
                    };
                    if (!id || !tabs.query || !tabs.get) return;
                    const query = tabs.query.bind(tabs);
                    const get = tabs.get.bind(tabs);
                    tabs.query = function(filter, callback) {
                        if (filter?.active !== true || !(filter.currentWindow || filter.lastFocusedWindow) ||
                            !Object.keys(filter).every(k => ['active','currentWindow','lastFocusedWindow'].includes(k)))
                            return query(...arguments);
                        const result = get(id).then(tab => [{ ...tab, active: true, highlighted: true, selected: true }], () => []);
                        if (typeof callback !== 'function') return result;
                        result.then(callback);
                    };
                });
                start.observe(document, { childList: true });
            })()JS" + std::to_string(it->second.tab) + ");";
        CefRefPtr<CefV8Value> result;
        CefRefPtr<CefV8Exception> error;
        context->Eval(script, "", 1, result, error);
    }

    IMPLEMENT_REFCOUNTING(PopupRenderer);
};
}

int main(int argc, char** argv) {
  CefScopedSandboxContext sandbox;
  if (!sandbox.Initialize(argc, argv)) return 1;
  CefScopedLibraryLoader loader;
  if (!loader.LoadInHelper()) return 1;
  return CefExecuteProcess(CefMainArgs(argc, argv), new PopupRenderer, nullptr);
}
