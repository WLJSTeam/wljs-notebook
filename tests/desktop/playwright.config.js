import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: '.',
  testMatch: '**/*.desktop.js',
  outputDir: '../../test-results/desktop-mcp',
  workers: 1, // The desktop API listens on a fixed port.
  reporter: 'list',
});
