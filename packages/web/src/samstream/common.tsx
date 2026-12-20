// SPDX-License-Identifier: AGPL-3.0-only
import React from 'react';
import { focusOn } from '@/lib/input';

export function Brand() {
  return (
    <div className="lg-wordmark">
      <img src="./logo.png" alt="" />
      SamStream
    </div>
  );
}

export function useStart(step: string, active = true) {
  React.useLayoutEffect(() => {
    if (!active) return;
    const id = requestAnimationFrame(() => {
      const target = document.querySelector<HTMLElement>(
        '.lg-stage [data-nav-start]'
      );
      if (target) focusOn(target);
    });
    return () => cancelAnimationFrame(id);
  }, [active, step]);
}
