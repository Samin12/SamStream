// SPDX-License-Identifier: AGPL-3.0-only
import { defineConfig } from '@lingui/cli';
import config from './lingui.config';

// Keep fork-only copy independent of the upstream Weblate catalogs.
export default defineConfig({
  ...config,
  locales: ['en-GB'],
  pseudoLocale: [],
  catalogs: [
    {
      path: '<rootDir>/src/samstream/locales/{locale}',
      include: ['src/samstream'],
    },
  ],
});
