# Local purchase auto-approvals — 2026-11-28

Complete. Andrew explicitly requested the earlier automatic-acceptance behavior after a real Sandbox purchase asked for Apple Account sign-in. Explained that this selects local Xcode StoreKit testing with simulated account state, not real DXS activation, then enabled the existing mode in the current registered simulator app.

No source change or rebuild was necessary. Retained native build d0b7e34d, the saved test202611281@dxs.xabber.com login and the single xabber.ios installation. Dismissed the Sandbox sign-in with Cancel, stopped the app and relaunched using a separate XcodeBuildMCP profile `local-auto-approvals`:

- XABBER_SIMULATOR_SERVICES=1
- XABBER_SIMULATOR_DIALOGS=0 (SimulatorServices.prepare sets SKTestSession.disableDialogs)
- DYLD_FRAMEWORK_PATH=/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/Library/Frameworks
- No XABBER_SIMULATOR_RESET flag; no transaction reset, restore or purchase initiated.

Opened Settings → Xabber Account. The cabinet visibly shows Simulator test / local account data, and its isolated fixture reports Basic. Opened the existing native Premium screen with $5 monthly/$50 yearly offers and an enabled Subscribe button. Left those offers open for Andrew. Storekitd at 20:26:53 local time explicitly reports XcodeTest for xabber.ios, confirming the environment; prices alone are not the proof. This config disables payment dialogs and uses the bundled configuration with transaction failures disabled.

The local fixture has its own older catalog (including 30 MiB Basic); it does not read or update live DXS entitlements or provision a gallery quota. Original real-service profile remains `original-catalog` with XABBER_SIMULATOR_SERVICES=0. Before a future real Sandbox test, detach the persisted per-bundle Octane/xabber.ios Xcode configuration and restart storekitd as recorded in native-premium-entry-and-storekit-environment-20261128.md; disabling the adapter flag alone is insufficient. Never misreport this run as server purchase validation.

No cabinet files changed or needed redeployment. Igor-specific vault paths are unavailable on this Mac; this task and the knowledge-base inbox note record the intentional environment change.
