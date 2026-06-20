import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["test/**/*.test.ts"],
    environment: "node",
    // Tests mock Playwright; no real browser, no network, no linkedin.com.
    testTimeout: 10_000,
  },
});
