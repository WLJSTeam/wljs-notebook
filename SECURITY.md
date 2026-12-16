## Privacy Policy

WLJS Notebook runs locally. The Electron desktop app automatically sends launch and crash diagnostics to Axiom’s EU Central endpoint.

### Desktop diagnostics

- Each app launch sends a timestamp, a random installation ID stored in the local WLJS profile, a fresh session ID, the OS and kernel release, CPU architecture, app and runtime versions, packaged-build status, and process uptime. The installation ID lets us estimate how many profiles use WLJS.
- Crash events identify the affected process and include the exit reason, code, or signal when available. An uncaught main-process exception reports its origin. If the previous session ended without recording a clean quit, the next launch includes its session ID. Power loss and forced quits can also cause this.
- When a running Wolfram kernel exits unexpectedly, its crash report includes up to ten of the latest lines from the desktop app’s stdout and stderr. These lines can contain paths, code, notebook output, or error messages printed by the app or its packages. Diagnostics are best effort and the app works offline.

### When the app may use the network
In addition to desktop diagnostics, WLJS Notebook can use the network when you use these features.
- Opening links or remote assets you add to a notebook.
- Using packages, examples, or resources hosted online that you choose to load.
- Checking for or downloading releases from GitHub (if you click to do so).
- Opening published notebooks via the `wljs-message://` URL scheme (if you click such links).

### Third-party component: Wolfram Engine
WLJS Notebook uses the **Wolfram Engine** to execute Wolfram Language code. The Wolfram Engine is developed by Wolfram Research, Inc. and **may contact Wolfram servers** for actions such as:
- Product activation and license validation (including entitlement checks).
- Downloading documentation, paclets, or other resources you request.
- Any other network activity covered by Wolfram’s own terms.

Those behaviors are governed by Wolfram’s licenses and policies, not ours. Please review:
- Wolfram Engine license and terms: https://www.wolfram.com/legal/terms/wolfram-engine.html

### Local data
- Your notebooks and settings are stored on your device or on the storage locations you choose.
- The desktop app keeps up to 100 lines in memory for the process log window. Wolfram kernel crash reports use the last ten available lines from this history.

### Your choices
- To block desktop diagnostics, restrict outbound connections to `eu-central-1.aws.edge.axiom.co`.
- Use the Wolfram Engine in an offline-licensed mode where permissible by Wolfram’s terms.
- Review and restrict your operating system’s network permissions and firewall rules.

### Questions or concerns
If you notice unexpected network activity or have privacy questions, please contact us via  
**GitHub Discussions:** https://github.com/JerryI/wolfram-js-frontend/discussions  
