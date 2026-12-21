// SPDX-License-Identifier: AGPL-3.0-only
import { t } from '@lingui/core/macro';
import { Trans } from '@lingui/react/macro';
import React from 'react';
import { BiMinusCircle, BiUndo } from 'react-icons/bi';
import { Button } from '@aiostreams/ui/button';
import { Modal } from '@aiostreams/ui/modal';
import { cn } from '@aiostreams/ui/core/styling';
import { CachedImage } from '@/components/cached-image';
import { landscapeUrl } from '@/lib/artwork/urls';
import { itemSubtitle, itemTitle } from '@/lib/format';
import { firstIn, focusOn, usingKeys } from '@/lib/input';
import { useContinueWatching } from '@/lib/jellyfin/queries';
import { useSession } from '@/lib/jellyfin/session';
import type { BaseItemDto } from '@/lib/jellyfin/types';

/** Keep the original rows in place for the remote and for Undo, even after
 * the last title has disappeared from Home behind the editor. */
export function ContinueEditor({
  title,
  items,
  editButton,
  close,
}: {
  title: string;
  items: BaseItemDto[] | null;
  editButton: React.RefObject<HTMLButtonElement | null>;
  close(): void;
}) {
  const { client } = useSession();
  const { isHidden, setHidden } = useContinueWatching();
  return (
    <Modal
      data-ui="dialog"
      data-name="continue-editor"
      open={!!items}
      onOpenChange={(open) => !open && close()}
      onCloseAutoFocus={(e) => {
        e.preventDefault();
        const rows = document.querySelector(
          '[data-page="home"]:not([inert]) [data-ui="home-rows"]'
        );
        const target = editButton.current ?? (rows && firstIn(rows));
        if (!target) return;
        if (usingKeys()) focusOn(target);
        else target.focus({ preventScroll: true });
      }}
      title={title}
      description={t`Remove a movie or a whole show without losing your place. Play it again to bring it back.`}
      descriptionClass="text-white/75"
      headerClass="pe-6 text-start"
      contentClass="max-w-xl max-sm:p-4"
      footer={
        <Button intent="white" className="rounded-full" onClick={close}>
          <Trans>Done</Trans>
        </Button>
      }
    >
      <div className="-mx-2 max-h-[50vh] space-y-1 overflow-y-auto p-1">
        {items?.map((item) => {
          const name = itemTitle(item);
          const hidden = isHidden(item);
          return (
            <button
              key={item.Id}
              type="button"
              data-name={hidden ? 'undo-resume' : 'remove-resume'}
              className="flex w-full items-center gap-2 rounded-xl p-2 text-start hover:bg-white/10 focus-visible:bg-white/10 sm:gap-3"
              onClick={() => setHidden(item, !hidden)}
            >
              <CachedImage
                alt=""
                loading="lazy"
                src={landscapeUrl(client, item, { maxWidth: 240 }) ?? undefined}
                className={cn(
                  'aspect-video w-24 flex-none rounded-md object-cover max-sm:w-14',
                  hidden && 'opacity-40'
                )}
              />
              <span className={cn('min-w-0 flex-1', hidden && 'text-white/70')}>
                <span
                  className={cn(
                    'line-clamp-2 font-semibold [overflow-wrap:anywhere]',
                    hidden && 'line-through'
                  )}
                >
                  {name}
                </span>
                <span className="block truncate text-sm text-white/70">
                  {itemSubtitle(item)}
                </span>
              </span>
              <span
                className={cn(
                  'flex items-center gap-1.5 rounded-full px-2 py-2 text-sm font-medium sm:px-3',
                  hidden ? 'bg-brand-500/20 text-brand-200' : 'bg-white/10'
                )}
              >
                {hidden ? (
                  <>
                    <BiUndo />
                    <Trans>Undo</Trans>
                  </>
                ) : (
                  <>
                    <BiMinusCircle />
                    <Trans>Remove</Trans>
                  </>
                )}
              </span>
            </button>
          );
        })}
      </div>
    </Modal>
  );
}
