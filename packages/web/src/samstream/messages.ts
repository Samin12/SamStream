// SPDX-License-Identifier: AGPL-3.0-only
import { t } from '@lingui/core/macro';

export const subtitleError = () =>
  t`Could not load subtitles. Try another track.`;

export const profileHelp = () =>
  t`Add or manage profiles on this TV. Each extra viewer has their own local favorites and progress.`;

export const tvSource = (tvVersion: string) => ({
  name: t`SamStream for LG`,
  help: t`SamStream ${tvVersion} · Based on AIOStreams by Viren070 and contributors · AGPL-3.0`,
  url: 'https://github.com/Samin12/SamStream/tree/main/lg',
});
