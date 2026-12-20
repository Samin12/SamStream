// SPDX-License-Identifier: AGPL-3.0-only
/* eslint-disable lingui/no-unlocalized-strings -- stable avatar names */
export const colors = [
  ['Iris', '#9285ff', '#4c34ae'],
  ['Ocean', '#5cdeda', '#00729f'],
  ['Ember', '#ffa35d', '#be3b52'],
  ['Petal', '#ff97c3', '#ab3667'],
  ['Fern', '#b2df64', '#188866'],
  ['Sky', '#7fbbff', '#335bc2'],
];
/* eslint-enable lingui/no-unlocalized-strings */

export function Face({ number }: { number: number }) {
  const [, top, bottom] = colors[number];
  const wink = number === 1 || number === 4;
  return (
    <span
      className="lg-face"
      style={{
        background: 'linear-gradient(145deg,' + top + ',' + bottom + ')',
      }}
    >
      <svg
        viewBox="0 0 100 100"
        fill="none"
        stroke="white"
        strokeWidth="5"
        strokeLinecap="round"
        aria-hidden="true"
      >
        {number === 2 ? (
          <>
            <path d="M11 37h78" />
            <path
              d="M14 37h31c-1 23-28 23-31 0zM55 37h31c-2 23-30 23-31 0z"
              fill="#291d42"
              stroke="#291d42"
            />
          </>
        ) : (
          <>
            <path
              d={number === 3 ? 'M22 43q7 -12 14 0' : 'M29 38v6'}
              strokeWidth="6"
            />
            <path
              d={wink || number === 3 ? 'M64 43q7 -12 14 0' : 'M71 38v6'}
              strokeWidth="6"
            />
          </>
        )}
        <path
          d={
            [
              'M30 62Q50 82 70 62',
              'M36 62Q52 77 68 59',
              'M41 65Q53 72 65 64',
              'M35 61Q50 91 65 61Z',
              'M32 62Q40 76 51 63Q62 76 70 62',
              'M34 64Q50 76 66 64',
            ][number]
          }
        />
        {number === 5 && (
          <path d="M14 28Q28 18 40 26M60 26Q72 18 86 28" strokeWidth="3" />
        )}
        {number === 3 && (
          <path d="M18 54h7M75 54h7" stroke="#ffd0c9" strokeWidth="4" />
        )}
      </svg>
    </span>
  );
}
