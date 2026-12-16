const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { stripVTControlCharacters } = require('node:util');

const ingestUrl = 'https://eu-central-1.aws.edge.axiom.co/v1/ingest/wljsnotebook';
const encodedToken = 'eGFhdC03Y2EzNGM3OS04NDEzLTQ2MTgtOTliYi01N2JmZjk3Zjg4OTI=';
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

// Only the primary instance owns this profile. Keep the install ID and active
// session together so an interrupted write cannot corrupt a previous launch.
async function openSession(app, sessionId) {
    try {
        const file = path.join(app.getPath('userData'), 'telemetry.json');
        const lastQuit = file + '.last-quit';
        let quitting = false;
        let publishing = false;
        app.once('quit', () => {
            quitting = true;
            if (!publishing) return;
            try {
                // Electron can exit immediately after 'quit'. A separate marker
                // also covers a quit while the async rename is in flight.
                fs.writeFileSync(lastQuit, sessionId, { mode: 0o600 });
            } catch {
                // Best effort during shutdown.
            }
        });

        const [previous, cleanSession] = await Promise.all([
            fs.promises.readFile(file, 'utf8').then(JSON.parse).catch(() => null),
            fs.promises.readFile(lastQuit, 'utf8').catch(() => null)
        ]);
        const installId = uuid.test(previous?.installId) ? previous.installId : randomUUID();
        if (!quitting) {
            const state = JSON.stringify({ installId, activeSession: sessionId });
            await fs.promises.writeFile(file + '.tmp', state, { mode: 0o600 });
            if (!quitting) {
                publishing = true;
                await fs.promises.rename(file + '.tmp', file);
            }
        }
        const previousSession = previous?.activeSession;
        return {
            installId,
            previousSession: uuid.test(previousSession) && previousSession !== cleanSession ? previousSession : undefined
        };
    } catch {
        // A read-only profile can still send events without an installation ID.
        return {};
    }
}

function startTelemetry(app, send = fetch, processEvents = process) {
    const sessionId = randomUUID();
    const session = openSession(app, sessionId);

    async function report(event, details) {
        try {
            const timestamp = new Date().toISOString();
            const uptime = Math.floor(process.uptime());
            const { installId, previousSession } = await session;
            const payload = {
                _time: timestamp,
                event,
                installation_id: installId,
                session_id: sessionId,
                app_version: app.getVersion(),
                packaged: app.isPackaged,
                os: process.platform,
                os_release: os.release(),
                architecture: process.arch,
                electron_version: process.versions.electron,
                chromium_version: process.versions.chrome,
                node_version: process.versions.node,
                uptime_seconds: uptime,
                previous_unclean_session_id: event === 'app_start' ? previousSession : undefined,
                ...details
            };
            const response = await send(ingestUrl, {
                method: 'POST',
                headers: {
                    Authorization: 'Bearer ' + Buffer.from(encodedToken, 'base64').toString('utf8'),
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify([payload]),
                redirect: 'error',
                signal: AbortSignal.timeout(5000)
            });
            await response.body?.cancel();
        } catch {
            // Telemetry failures must stay silent and never affect the notebook.
        }
    }

    void report('app_start');

    function reportProcessExit(type, { reason, exitCode }) {
        if (reason === 'clean-exit' || reason === 'killed') return;
        void report('process_crash', { process_type: type, reason, exit_code: exitCode });
    }

    app.on('render-process-gone', (_event, _contents, details) => reportProcessExit('renderer', details));
    app.on('child-process-gone', (_event, details) => reportProcessExit(details.type, details));
    processEvents.on('uncaughtExceptionMonitor', (_error, origin) => {
        void report('main_process_exception', { process_type: 'main', reason: origin });
    });

    return (exitCode, signal, logLines = []) => {
        void report('process_crash', {
            process_type: 'wolfram',
            reason: 'unexpected-exit',
            exit_code: exitCode,
            signal,
            recent_log_lines: logLines.slice(-10).map(line => stripVTControlCharacters(line))
        });
    };
}

module.exports = { startTelemetry };
