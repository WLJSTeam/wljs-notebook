const RELEASES_URL = 'https://github.com/WLJSTeam/wljs-notebook/releases';
const LATEST_RELEASE_API = 'https://api.github.com/repos/WLJSTeam/wljs-notebook/releases/latest';

function compareVersions(first, second) {
    const parse = version => {
        const match = /^v?(\d+)\.(\d+)\.(\d+)(?:-([\w.-]+))?(?:\+[\w.-]+)?$/.exec(version);
        return match && {
            numbers: match.slice(1, 4).map(Number),
            prerelease: match[4]
        };
    };
    const a = parse(first);
    const b = parse(second);
    if (!a || !b) return 0;

    for (let index = 0; index < 3; index++) {
        if (a.numbers[index] !== b.numbers[index]) {
            return Math.sign(a.numbers[index] - b.numbers[index]);
        }
    }
    if (a.prerelease && !b.prerelease) return -1;
    if (!a.prerelease && b.prerelease) return 1;
    return 0;
}

function fetchLatestRelease(https) {
    return new Promise((resolve, reject) => {
        const request = https.get(LATEST_RELEASE_API, {
            headers: {
                Accept: 'application/vnd.github+json',
                'User-Agent': 'wljs-notebook'
            }
        }, response => {
            if (response.statusCode !== 200) {
                response.resume();
                reject(new Error(`GitHub release check returned HTTP ${response.statusCode}`));
                return;
            }
            let body = '';
            response.setEncoding('utf8');
            response.on('data', chunk => {
                body += chunk;
                if (body.length > 1024 * 1024) request.destroy(new Error('GitHub release response is too large'));
            });
            response.on('end', () => {
                try {
                    resolve(JSON.parse(body));
                } catch (error) {
                    reject(error);
                }
            });
            response.on('error', reject);
        });
        request.setTimeout(10000, () => request.destroy(new Error('GitHub release check timed out')));
        request.on('error', reject);
    });
}

function createUpdateManager({ app, appDataFolder, autoUpdater, dialog, fs, https, path, platform, shell }) {
    const preferencesPath = path.join(appDataFolder, 'update-preferences.json');

    function skippedVersion() {
        try {
            return JSON.parse(fs.readFileSync(preferencesPath, 'utf8')).skippedVersion;
        } catch {
            return null;
        }
    }

    function skipVersion(version) {
        fs.mkdirSync(appDataFolder, { recursive: true });
        fs.writeFileSync(preferencesPath, JSON.stringify({ skippedVersion: version }));
    }

    async function askAboutUpdate(version) {
        if (skippedVersion() === version) return false;
        const linux = platform === 'linux';
        const { response } = await dialog.showMessageBox({
            type: 'question',
            title: 'WLJS Notebook update',
            message: `WLJS Notebook ${version} is available. Update now?`,
            detail: linux
                ? 'Yes opens the GitHub releases page so you can download and install the update manually.'
                : 'Yes downloads the update. It will be installed when you quit WLJS Notebook.',
            buttons: ['Yes', 'No'],
            defaultId: 0,
            cancelId: 1,
            noLink: true
        });
        if (response === 0) return true;
        skipVersion(version);
        return false;
    }

    async function checkForUpdates() {
        if (!app.isPackaged) return;

        if (platform === 'linux') {
            const release = await fetchLatestRelease(https);
            const version = release.tag_name?.replace(/^v/, '');
            if (!version || compareVersions(version, app.getVersion()) <= 0) return;
            if (await askAboutUpdate(version)) await shell.openExternal(RELEASES_URL);
            return;
        }

        autoUpdater.autoDownload = false;
        autoUpdater.autoInstallOnAppQuit = false;
        const result = await autoUpdater.checkForUpdates();
        const version = result?.updateInfo?.version;
        if (!result?.isUpdateAvailable || !version) return;
        if (await askAboutUpdate(version)) {
            autoUpdater.autoInstallOnAppQuit = true;
            await autoUpdater.downloadUpdate();
        }
    }

    if (platform !== 'linux') {
        autoUpdater.on('error', error => console.error('Update error:', error));
    }

    return { checkForUpdates };
}

module.exports = { createUpdateManager, compareVersions, fetchLatestRelease };
