// SPDX-License-Identifier: AGPL-3.0-only
import { JellyfinClient } from '@/lib/jellyfin/client';
import { DEFAULT_PLAYBACK } from './defaults';
import { ViewerLibrary } from './library';

export { DEFAULT_PLAYBACK } from './defaults';

/**
 * Each playback reporter keeps this client, including its last, asynchronous
 * stop report. Switching viewers never retargets a request already in flight.
 */
export class ViewerClient extends JellyfinClient {
  private readonly library: ViewerLibrary;
  override readonly deviceId: string;
  override readonly deviceName: string;

  constructor(
    source: JellyfinClient,
    readonly userId: string,
    readonly scope: string,
    readonly primary: boolean
  ) {
    super(source.base, source.token);
    this.deviceId = source.deviceId;
    this.deviceName = source.deviceName;
    this.library = new ViewerLibrary({
      userId,
      scope,
      primary,
      defaults: DEFAULT_PLAYBACK,
      storage: window.localStorage,
      send: source.request.bind(source),
    });
  }

  override withToken(token: string): ViewerClient {
    return new ViewerClient(
      super.withToken(token),
      this.userId,
      this.scope,
      this.primary
    );
  }

  override async request<T>(
    ...args: Parameters<JellyfinClient['request']>
  ): Promise<T> {
    return (await this.library.request(...args)) as T;
  }
}
