const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { EventEmitter } = require('node:events');

const { createExtensionManager } = require('./main/extension-manager');
const { createShowErrorBoxHandler } = require('./main/ipc-handlers');
const { createMenuManager } = require('./main/menu-manager');
const { createWolframRuntime } = require('./main/wolfram-runtime');
const { startTelemetry } = require('./main/telemetry');
const { createUpdateManager, compareVersions } = require('./main/update-manager');
const {
    ProcessLogBuffer,
    createProcessLogWindow,
    installProcessLogCapture
} = require('./main/process-log-buffer');

test('version comparison handles newer releases and stable releases after previews', () => {
    assert.equal(compareVersions('v3.3.0', '3.2.2'), 1);
    assert.equal(compareVersions('3.2.1', '3.2.2'), -1);
    assert.equal(compareVersions('3.2.2', '3.2.2-beta.1'), 1);
});

test('declining an update skips only that version and never downloads it', async t => {
    const appDataFolder = fs.mkdtempSync(path.join(os.tmpdir(), 'wljs-update-'));
    t.after(() => fs.rmSync(appDataFolder, { recursive: true, force: true }));

    let version = '3.2.3';
    let response = 1;
    let promptCount = 0;
    let downloadCount = 0;
    let promptOptions;
    const autoUpdater = new EventEmitter();
    autoUpdater.checkForUpdates = async () => ({ isUpdateAvailable: true, updateInfo: { version } });
    autoUpdater.downloadUpdate = async () => { downloadCount++; };
    const options = {
        app: { isPackaged: true }, appDataFolder, autoUpdater,
        dialog: { showMessageBox: async options => { promptCount++; promptOptions = options; return { response }; } },
        fs, https: {}, path, platform: 'darwin', shell: {}
    };

    await createUpdateManager(options).checkForUpdates();
    assert.equal(promptCount, 1);
    assert.deepEqual(promptOptions.buttons, ['Yes', 'No']);
    assert.equal(promptOptions.cancelId, 1);
    assert.equal(downloadCount, 0);
    assert.equal(autoUpdater.autoDownload, false);
    assert.equal(autoUpdater.autoInstallOnAppQuit, false);
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(appDataFolder, 'update-preferences.json'))), {
        skippedVersion: '3.2.3'
    });

    await createUpdateManager(options).checkForUpdates();
    assert.equal(promptCount, 1);

    version = '3.2.4';
    response = 0;
    await createUpdateManager(options).checkForUpdates();
    assert.equal(promptCount, 2);
    assert.equal(downloadCount, 1);
    assert.equal(autoUpdater.autoInstallOnAppQuit, true);
});

test('Linux opens releases only after consent and skips a declined version', async t => {
    const appDataFolder = fs.mkdtempSync(path.join(os.tmpdir(), 'wljs-linux-update-'));
    t.after(() => fs.rmSync(appDataFolder, { recursive: true, force: true }));

    let version = 'v3.2.3';
    let response = 1;
    let promptCount = 0;
    let promptOptions;
    const opened = [];
    const https = {
        get(url, options, callback) {
            assert.match(url, /releases\/latest$/);
            const request = new EventEmitter();
            request.setTimeout = () => {};
            request.destroy = error => request.emit('error', error);
            const result = new EventEmitter();
            result.statusCode = 200;
            result.setEncoding = () => {};
            setImmediate(() => {
                callback(result);
                result.emit('data', JSON.stringify({ tag_name: version }));
                result.emit('end');
            });
            return request;
        }
    };
    const options = {
        app: { isPackaged: true, getVersion: () => '3.2.2' }, appDataFolder,
        autoUpdater: {},
        dialog: { showMessageBox: async options => { promptCount++; promptOptions = options; return { response }; } },
        fs, https, path, platform: 'linux',
        shell: { openExternal: async url => opened.push(url) }
    };

    await createUpdateManager(options).checkForUpdates();
    await createUpdateManager(options).checkForUpdates();
    assert.equal(promptCount, 1);
    assert.match(promptOptions.detail, /download and install the update manually/);
    assert.deepEqual(opened, []);

    version = 'v3.2.4';
    response = 0;
    await createUpdateManager(options).checkForUpdates();
    assert.equal(promptCount, 2);
    assert.deepEqual(opened, ['https://github.com/WLJSTeam/wljs-notebook/releases']);
});

test('error boxes with the same content are deduplicated across senders', async () => {
    let currentTime = 0;
    const pendingDialogs = [];
    const shownDialogs = [];
    const timers = [];
    const dialog = {
        showErrorBox(title, content) {
            shownDialogs.push({ title, content });
            return new Promise(resolve => pendingDialogs.push(resolve));
        }
    };
    const handler = createShowErrorBoxHandler(dialog, {
        now: () => currentTime,
        setTimer(callback, delay) {
            timers.push({ callback, delay });
            return { unref() {} };
        }
    });

    const first = handler({ sender: 'first-window' }, { title: 'First', content: 'same error' });
    const suppressedWhileOpen = await handler(
        { sender: 'second-window' },
        { title: 'Second', content: 'same error' }
    );

    assert.equal(suppressedWhileOpen, undefined);
    assert.deepEqual(shownDialogs, [{ title: 'First', content: 'same error' }]);

    pendingDialogs.shift()(undefined);
    await first;

    const suppressedDuringCooldown = await handler(
        { sender: 'second-window' },
        { title: 'Second', content: 'same error' }
    );
    assert.equal(suppressedDuringCooldown, undefined);
    assert.equal(shownDialogs.length, 1);

    currentTime = 3000;
    const afterCooldown = handler(
        { sender: 'second-window' },
        { title: 'Second', content: 'same error' }
    );
    assert.equal(shownDialogs.length, 2);

    pendingDialogs.shift()(undefined);
    await afterCooldown;
    assert.equal(timers.length, 2);
});

test('extension lifecycle loads a module once and preserves phase order', async (t) => {
    const fixtureRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'wljs-electron-extension-'));
    t.after(() => fs.rmSync(fixtureRoot, { recursive: true, force: true }));

    const extensionDirectory = path.join(fixtureRoot, 'sample-extension');
    fs.mkdirSync(extensionDirectory);
    fs.writeFileSync(path.join(extensionDirectory, 'package.json'), JSON.stringify({
        'wljs-meta': { electron: './electron.cjs' }
    }));
    fs.writeFileSync(path.join(extensionDirectory, 'electron.cjs'), `
        const calls = [];
        module.exports = {
            calls,
            prolog(app, context, args) { calls.push(['prolog', app.name, context, args]); },
            epilog(app, context, args) { calls.push(['epilog', app.name, context, args]); },
            close() { calls.push(['close']); }
        };
    `);

    const manager = createExtensionManager({ name: 'WLJS' });
    manager.discover([fixtureRoot]);

    await manager.start('prolog', ['--example']);
    await manager.start('epilog');
    assert.equal(manager.hasCloseHandlers(), true);
    await manager.close();
    await manager.close();

    const extension = require(path.join(extensionDirectory, 'electron.cjs'));
    assert.deepEqual(extension.calls, [
        ['prolog', 'WLJS', {}, ['--example']],
        ['epilog', 'WLJS', {}, []],
        ['close']
    ]);
});

test('extension discovery ignores missing roots and malformed entries', async () => {
    const manager = createExtensionManager({});
    manager.discover(['/path/that/does/not/exist']);
    await manager.start('prolog');
    assert.equal(manager.hasCloseHandlers(), false);
});

test('menu manager resolves the platform shortcut table from its new location', () => {
    const templates = [];
    let processLogCalls = 0;
    const manager = createMenuManager({
        Menu: {
            buildFromTemplate(template) {
                templates.push(template);
                return template;
            }
        },
        app: { name: 'WLJS' },
        appDataFolder: '/missing',
        contextMenuExtensions: [],
        createWindow() {},
        dialog: {},
        extensionManager: {},
        fs: { existsSync: () => false },
        isMac: process.platform === 'darwin',
        path,
        rootAppFolder: '/app',
        server: {},
        shell: {},
        showProcessLogs: () => processLogCalls++,
        userExtensions: '/extensions',
        windows: {}
    });

    assert.equal(manager.shortcut('save'), process.platform === 'darwin' ? 'Cmd+S' : 'Ctrl+S');
    assert.equal(manager.shortcut('missing-shortcut'), undefined);

    const emptyPlugins = { kernel: [], edit: [], view: [], file: [], misc: [] };
    manager.buildMenu({ plugins: emptyPlugins });
    const miscMenu = templates[1].find(item => item.label === 'Misc');
    miscMenu.submenu.find(item => item.label === 'Show logs').click();
    manager.callFakeMenu.showProcessLogs();
    assert.equal(processLogCalls, 2);
});

test('fake menu zoom changes the main-process webContents state', () => {
    let zoomFactor = 0.75;
    const webContents = {
        getZoomFactor: () => zoomFactor,
        setZoomFactor: value => {
            zoomFactor = value;
        },
        setZoomLevel: level => {
            zoomFactor = 1.2 ** level;
        }
    };

    const manager = createMenuManager({
        Menu: { buildFromTemplate: template => template },
        app: { name: 'WLJS' },
        appDataFolder: '/missing',
        contextMenuExtensions: [],
        createWindow() {},
        dialog: {},
        extensionManager: {},
        fs: { existsSync: () => false },
        isMac: false,
        path,
        rootAppFolder: '/app',
        server: {},
        shell: {},
        showProcessLogs() {},
        userExtensions: '/extensions',
        windows: { focused: { win: { webContents } } }
    });

    manager.callFakeMenu.zoomReset();
    assert.equal(zoomFactor, 1);
    manager.callFakeMenu.zoomIn();
    assert.equal(zoomFactor, 1.5);
    manager.callFakeMenu.zoomOut();
    assert.equal(zoomFactor, 1);
});

test('process log buffer preserves stream order and evicts the oldest lines', () => {
    const buffer = new ProcessLogBuffer({ capacity: 3 });

    buffer.append('stdout', 'one\ntwo\n');
    buffer.append('stderr', 'problem\n');
    buffer.append('stdout', 'four\n');

    assert.deepEqual(buffer.snapshot(), [
        '[stdout] two',
        '[stderr] problem',
        '[stdout] four'
    ]);
});

test('process log buffer handles split writes, CRLF, and bounded partial lines', () => {
    const buffer = new ProcessLogBuffer({ capacity: 2, maxLineLength: 5 });

    buffer.append('stdout', Buffer.from('abc'));
    buffer.append('stdout', 'def\r\n');
    buffer.append('stderr', 'pending');

    assert.deepEqual(buffer.snapshot(), [
        '[stdout] abcde… [line truncated]',
        '[stderr] pendi… [line truncated]'
    ]);
});

test('process log capture forwards writes and can restore both streams', () => {
    const stdout = createFakeStream();
    const stderr = createFakeStream();
    const originalStdoutWrite = stdout.write;
    const originalStderrWrite = stderr.write;
    const capture = installProcessLogCapture({ stdout, stderr, capacity: 2 });

    assert.equal(stdout.write('hello\n'), false);
    assert.equal(stderr.write('oops\n'), false);
    assert.deepEqual(capture.buffer.snapshot(), ['[stdout] hello', '[stderr] oops']);
    assert.deepEqual(stdout.writes, ['hello\n']);
    assert.deepEqual(stderr.writes, ['oops\n']);

    capture.restore();
    assert.equal(stdout.write, originalStdoutWrite);
    assert.equal(stderr.write, originalStderrWrite);
});

test('process log capture tolerates unavailable GUI output streams', () => {
    const capture = installProcessLogCapture({ stdout: null, stderr: null, capacity: 1 });
    capture.buffer.append('stdout', 'partial');
    capture.buffer.append('stderr', 'latest');

    assert.deepEqual(capture.buffer.snapshot(), ['[stderr] latest']);
    assert.doesNotThrow(() => capture.restore());
});

test('process log window is sandboxed and escapes captured text', async () => {
    let options;
    let loadedUrl;

    class FakeBrowserWindow {
        constructor(windowOptions) {
            options = windowOptions;
        }

        once(event, callback) {
            if (event === 'closed') this.closed = callback;
        }

        loadURL(url) {
            loadedUrl = url;
            return Promise.resolve();
        }

        isDestroyed() {
            return false;
        }

        destroy() {}
    }

    const win = createProcessLogWindow(FakeBrowserWindow, ['[stdout] <unsafe>&\x1b[31mred']);
    await Promise.resolve();

    assert.deepEqual(options.webPreferences, {
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true
    });

    const html = decodeURIComponent(loadedUrl.slice(loadedUrl.indexOf(',') + 1));
    assert.match(html, /\[stdout\] &lt;unsafe&gt;&amp;red/);
    assert.doesNotMatch(html, /\x1b\[31m/);
    win.closed();
});

test('telemetry counts profiles across launches and marks only interrupted sessions', async t => {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'wljs-telemetry-'));
    t.after(() => fs.rmSync(profile, { recursive: true, force: true }));
    const launches = [];
    async function launch() {
        const app = Object.assign(new EventEmitter(), {
            getPath: () => profile, getVersion: () => '3.4.0', isPackaged: true
        });
        await new Promise(sent => {
            startTelemetry(app, (_url, options) => {
                launches.push(JSON.parse(options.body)[0]);
                sent();
                return new Response(null, { status: 403 });
            }, new EventEmitter());
        });
        return app;
    }
    (await launch()).emit('quit');
    await launch();
    (await launch()).emit('quit');
    assert.equal(launches.length, 3);
    const [first, interrupted, next] = launches;
    assert.equal(first.event, 'app_start');
    assert.equal(first.os, process.platform);
    assert.equal(first.architecture, process.arch);
    assert.match(first.installation_id, /^[a-f0-9-]{36}$/);
    assert.equal(new Set(launches.map(e => e.installation_id)).size, 1);
    assert.equal(new Set(launches.map(e => e.session_id)).size, 3);
    assert.equal(interrupted.previous_unclean_session_id, undefined);
    assert.equal(next.previous_unclean_session_id, interrupted.session_id);
});

test('startup and crash handlers return while profile I/O and delivery are pending', async t => {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'wljs-slow-telemetry-'));
    t.after(() => fs.rmSync(profile, { recursive: true, force: true }));
    const profileRead = Promise.withResolvers();
    const requestsStarted = Promise.withResolvers();
    const delivery = Promise.withResolvers();
    t.mock.method(fs.promises, 'readFile', () => profileRead.promise);
    const app = Object.assign(new EventEmitter(), { getPath: () => profile, getVersion: () => 'test' });
    const events = [];
    const reportCrash = startTelemetry(app, (_url, options) => {
        events.push(JSON.parse(options.body)[0]);
        if (events.length === 2) requestsStarted.resolve();
        return delivery.promise;
    }, new EventEmitter());

    const logs = new ProcessLogBuffer();
    for (let i = 0; i < 110; i++) logs.append('stdout', `line ${i}\n`);
    logs.append('stderr', '\x1b[31mfinal partial line\x1b[0m');
    reportCrash(23, 'SIGABRT', logs.snapshot());
    logs.append('stdout', 'after the crash\n');
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(events.length, 0);
    profileRead.resolve('null');
    await requestsStarted.promise;
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(events.map(e => e.event), ['app_start', 'process_crash']);
    assert.equal(events[0].installation_id, events[1].installation_id);
    assert.equal('recent_log_lines' in events[0], false);
    assert.deepEqual(events[1].recent_log_lines, [
        ...Array.from({ length: 9 }, (_, i) => `[stdout] line ${101 + i}`),
        '[stderr] final partial line'
    ]);
    app.emit('quit');
    delivery.resolve(new Response(null));
});

test('telemetry posts crash details and tolerates offline delivery and an unavailable profile', async () => {
    const app = Object.assign(new EventEmitter(), {
        getPath() { throw new Error('profile unavailable'); },
        getVersion: () => 'test'
    });
    const processEvents = new EventEmitter();
    const requests = [];
    startTelemetry(app, async (url, options) => {
        requests.push({ url, options });
        throw new Error('offline');
    }, processEvents);
    app.emit('render-process-gone', {}, {}, { reason: 'clean-exit', exitCode: 0 });
    app.emit('child-process-gone', {}, { type: 'GPU', reason: 'killed', exitCode: 9 });
    app.emit('render-process-gone', {}, {}, { reason: 'oom', exitCode: 42 });
    app.emit('child-process-gone', {}, { type: 'GPU', reason: 'crashed', exitCode: 11 });
    processEvents.emit('uncaughtExceptionMonitor', new Error('private content'), 'uncaughtException');
    await new Promise(resolve => setImmediate(resolve));

    assert.equal(requests.length, 4);
    for (const { url, options } of requests) {
        assert.equal(url, 'https://eu-central-1.aws.edge.axiom.co/v1/ingest/wljsnotebook');
        assert.equal(options.method, 'POST');
        assert.ok(options.headers.Authorization.startsWith('Bearer '));
        assert.equal(options.headers['Content-Type'], 'application/json');
        assert.equal(options.redirect, 'error');
        assert.ok(options.signal instanceof AbortSignal);
        assert.doesNotMatch(options.body, /private content/);
    }
    const events = requests.map(({ options }) => JSON.parse(options.body)[0]);
    assert.deepEqual(events.map(e => [e.event, e.process_type, e.reason, e.exit_code]), [
        ['app_start', undefined, undefined, undefined],
        ['process_crash', 'renderer', 'oom', 42],
        ['process_crash', 'GPU', 'crashed', 11],
        ['main_process_exception', 'main', 'uncaughtException', undefined]
    ]);
});

test('Wolfram runtime opens process logs after an unexpected active-session exit', async () => {
    const harness = createWolframHarness();

    harness.runtime.checkWolfram(undefined, () => {
        harness.server.running = true;
    }, {});
    harness.program.stdout.emit('data', Buffer.from('Wolfram'));
    harness.program.emit('close', 23, 'SIGABRT');
    await new Promise(resolve => setImmediate(resolve));

    assert.equal(harness.processLogCalls(), 1);
    assert.deepEqual(harness.kernelCrashes, [[23, 'SIGABRT']]);
});

test('Wolfram runtime does not open process logs during an intentional shutdown', async () => {
    const harness = createWolframHarness();

    harness.runtime.checkWolfram(undefined, () => {
        harness.server.running = true;
    }, {});
    harness.program.stdout.emit('data', Buffer.from('Wolfram'));
    harness.server.running = false;
    harness.program.emit('close', 0, null);
    await new Promise(resolve => setImmediate(resolve));

    assert.equal(harness.processLogCalls(), 0);
    assert.deepEqual(harness.kernelCrashes, []);
});

function createFakeStream() {
    return {
        writes: [],
        write(chunk) {
            this.writes.push(chunk);
            return false;
        }
    };
}

function createWolframHarness() {
    const program = new EventEmitter();
    program.stdout = Object.assign(new EventEmitter(), {
        destroy() {},
        setEncoding() {}
    });
    program.stderr = Object.assign(new EventEmitter(), { destroy() {} });
    program.stdin = { end() {}, write() {} };
    program.kill = () => {};

    const server = {
        down: false,
        running: false,
        startedQ: false,
        wolfram: { args: [], path: 'wolframscript' }
    };
    const windows = {
        log: {
            clear() {},
            info() {},
            print() {}
        }
    };
    let logCalls = 0;
    const kernelCrashes = [];

    const runtime = createWolframRuntime({
        app: { getVersion: () => 'test', quit() {} },
        appDataFolder: '/missing',
        dialog: { showErrorBox() {} },
        exec() {},
        fs: { existsSync: () => false },
        isMac: false,
        path,
        reportKernelCrash: (code, signal) => kernelCrashes.push([code, signal]),
        server,
        session: { defaultSession: { clearCache() {}, clearStorageData() {} } },
        shell: {},
        showProcessLogs: () => logCalls++,
        spawn: () => program,
        uuid4: () => 'test-id',
        windows,
        workingDir: '/tmp'
    });

    return { program, runtime, server, kernelCrashes, processLogCalls: () => logCalls };
}
