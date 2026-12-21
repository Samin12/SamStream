// SPDX-License-Identifier: AGPL-3.0-only
import { t } from '@lingui/core/macro';
import { Switch } from '@aiostreams/ui/switch';
import { SettingsCard } from '@/app/settings/_components/settings-card';
import { useSetting } from '@/lib/settings';
import { englishLookup } from './english-lookup';

export function EnglishSettings() {
  const [enabled, update] = useSetting(englishLookup);
  return (
    <SettingsCard name="open-subtitles" title={t`OpenSubtitles`} holds="local">
      <Switch
        side="right"
        label={t`Find missing English subtitles`}
        help={t`With English first and subtitles set to Always, check OpenSubtitles via Stremio for a full track. Stremio receives your IP address, the IMDb ID and, for shows, the season and episode numbers. Only this profile on this TV uses this setting.`}
        value={enabled}
        onValueChange={update}
      />
    </SettingsCard>
  );
}
