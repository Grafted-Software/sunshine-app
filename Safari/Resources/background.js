// Forwards each content-script message to the native handler
// (SafariWebExtensionHandler), and reports setup state for the app's Safari
// checklist. Safari ignores the application id.
const ext = globalThis.browser || globalThis.chrome;
const native = (message) => ext.runtime.sendNativeMessage("application.id", message).catch(() => null);

// True once All Websites → Allow is on; undefined when the API can't tell.
const allSites = async () => {
    try {
        return await ext.permissions.contains({ origins: ["<all_urls>"] });
    } catch (e) {
        return undefined;
    }
};

// Whether Allow in Private Browsing is on; undefined when Safari can't tell.
const privateTabs = async () => {
    try {
        return await ext.extension.isAllowedIncognitoAccess();
    } catch (e) {
        return undefined;
    }
};

const setup = async (message) => native({ ...message, allSites: await allSites(), privateTabs: await privateTabs() });
const reportSetup = () => setup({ type: "setup" });

ext.runtime.onMessage.addListener((message, sender) => {
    if (message && message.type === "ping") {
        return setup(message);
    }
    return native(message).then((reply) => {
        // A frame can cover only itself: ask the page's own script to cover the tab.
        if (reply && reply.warn && sender && sender.tab && sender.frameId) {
            Promise.resolve(ext.tabs.sendMessage(sender.tab.id, { type: "cover", warn: reply.warn }, { frameId: 0 }))
                .catch(() => {});
        }
        return reply;
    });
});
ext.runtime.onStartup.addListener(reportSetup);
ext.runtime.onInstalled.addListener(reportSetup);
if (ext.permissions && ext.permissions.onAdded && ext.permissions.onRemoved) {
    ext.permissions.onAdded.addListener(reportSetup);
    ext.permissions.onRemoved.addListener(reportSetup);
}
