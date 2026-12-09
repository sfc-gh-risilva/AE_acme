'use client';

import type { MapCountry } from '@/lib/geo';
import { MAP_HEIGHT, MAP_WIDTH } from '@/lib/geo';
import { count, pct, usd } from '@/lib/fmt';
import { countryTotals, metricByKey, rank, scale, type NetworkBranch } from '@/lib/network';
import { cn } from '@/lib/utils';
import Link from 'next/link';
import { useMemo, useState } from 'react';

const BRASS = '#d8b26a';
const EMBER = '#e8806a';
const FORMAT = { usd, pct, count } as const;

/** Brass to ember for a rate: the higher the churn, the warmer the bubble. */
function mix(t: number): string {
  const a = [0xd8, 0xb2, 0x6a];
  const b = [0xe8, 0x80, 0x6a];
  const c = a.map((v, i) => Math.round(v + (b[i] - v) * Math.min(1, Math.max(0, t))));
  return `rgb(${c[0]} ${c[1]} ${c[2]})`;
}

export function NetworkMap({
  countries,
  branches,
  metricKey,
  selected,
  branchHref,
}: {
  countries: MapCountry[];
  branches: NetworkBranch[];
  metricKey: string;
  selected: number | null;
  /** Link target for a branch, so a click on a bubble scopes the whole app to it. */
  branchHref: Record<number, string>;
}) {
  const metric = metricByKey(metricKey);
  const [hover, setHover] = useState<number | null>(null);

  const { max, topFive, totals, labels } = useMemo(() => {
    const values = branches.map((b) => metric.value(b));
    const totals = countryTotals(metric, branches);
    const byCode = new Map<string, { x: number; y: number; n: number }>();
    for (const b of branches) {
      const e = byCode.get(b.country) ?? { x: 0, y: 0, n: 0 };
      byCode.set(b.country, { x: e.x + b.x, y: e.y + b.y, n: e.n + 1 });
    }
    return {
      max: Math.max(0, ...values),
      topFive: new Set(rank(metric, branches, 5).map((b) => b.id)),
      totals: new Map(totals.map((t) => [t.code, t])),
      labels: [...byCode.entries()].map(([code, e]) => ({ code, x: e.x / e.n, y: e.y / e.n })),
    };
  }, [branches, metric]);

  const maxCountry = Math.max(0, ...[...totals.values()].map((t) => t.value));
  const active = branches.find((b) => b.id === hover) ?? null;
  const fmt = FORMAT[metric.unit];
  const radius = (b: NetworkBranch) => 2.8 + scale(metric.value(b), max) * 8.5;
  const sorted = useMemo(() => [...branches].sort((a, b) => metric.value(b) - metric.value(a)), [branches, metric]);

  return (
    <div
      className="relative overflow-hidden rounded-xl"
      style={{ background: 'radial-gradient(120% 90% at 30% 15%, #17392d 0%, #0f2a20 55%, #08120d 100%)' }}
    >
      <div
        aria-hidden
        className="pointer-events-none absolute inset-0 opacity-60"
        style={{
          backgroundImage: 'radial-gradient(rgb(236 228 208 / 0.09) 1px, transparent 1px)',
          backgroundSize: '22px 22px',
        }}
      />
      <svg
        viewBox={`0 0 ${MAP_WIDTH} ${MAP_HEIGHT}`}
        className="relative mx-auto block h-auto max-h-[78vh] w-full"
        role="img"
        aria-label={`Map of ${branches.length} branches across Latin America, sized by ${metric.label.toLowerCase()}`}
        onMouseLeave={() => setHover(null)}
      >
        <g>
          {countries.map((c, i) => {
            const total = c.code ? totals.get(c.code) : undefined;
            const heat = total && maxCountry > 0 ? Math.sqrt(total.value / maxCountry) : 0;
            return (
              <path
                key={c.id}
                d={c.d}
                className="map-country"
                style={{ animationDelay: `${Math.min(i, 30) * 18}ms` }}
                fill={c.code ? BRASS : 'rgb(236 228 208)'}
                fillOpacity={c.code ? 0.1 + heat * 0.32 : 0.05}
                stroke={c.code ? BRASS : 'rgb(236 228 208)'}
                strokeOpacity={c.code ? 0.6 : 0.14}
                strokeWidth={c.code ? 0.9 : 0.5}
                strokeLinejoin="round"
              >
                <title>
                  {c.name}
                  {total ? `: ${fmt(total.value)} ${metric.label.toLowerCase()}, ${total.branches} branches` : ''}
                </title>
              </path>
            );
          })}
        </g>

        <g>
          {sorted
            .slice()
            .reverse()
            .map((b, i) => {
              const r = radius(b);
              const fill = metric.key === 'churn' ? mix(max > 0 ? metric.value(b) / max : 0) : BRASS;
              const isSelected = selected === b.id;
              const dim = selected !== null && !isSelected;
              return (
                <g key={b.id} transform={`translate(${b.x} ${b.y})`} opacity={dim ? 0.35 : 1}>
                  <g className="map-bubble" style={{ animationDelay: `${450 + i * 7}ms` }}>
                    {topFive.has(b.id) ? <circle r={r} fill={fill} className="map-pulse" opacity={0.35} /> : null}
                    <Link href={branchHref[b.id] ?? '#'} scroll={false} aria-label={`${b.name}, ${b.city}`}>
                      <circle
                        r={r}
                        fill={fill}
                        fillOpacity={0.88}
                        style={{ filter: topFive.has(b.id) ? 'drop-shadow(0 0 7px rgb(216 178 106 / 0.75))' : undefined }}
                        stroke={isSelected ? '#fff' : '#08120d'}
                        strokeWidth={isSelected ? 2 : 1}
                        tabIndex={0}
                        className="cursor-pointer outline-none transition-[stroke-width,fill-opacity] hover:fill-opacity-100 focus-visible:stroke-white"
                        onMouseEnter={() => setHover(b.id)}
                        onFocus={() => setHover(b.id)}
                        onBlur={() => setHover(null)}
                      />
                    </Link>
                  </g>
                </g>
              );
            })}
        </g>

        <g aria-hidden>
          {labels.map((l) => (
            <text
              key={l.code}
              x={l.x}
              y={l.y - 26}
              textAnchor="middle"
              className="fill-[#efe6d0] text-[12px] font-semibold"
              style={{ letterSpacing: '0.2em', paintOrder: 'stroke', stroke: '#08120d', strokeWidth: 3, opacity: 0.85 }}
            >
              {l.code}
            </text>
          ))}
        </g>
      </svg>

      {active ? (
        <div
          role="status"
          className={cn(
            'pointer-events-none absolute z-10 w-56 rounded-lg border border-white/10 bg-[#0b1d16]/95 p-3 text-xs text-[#efe6d0] shadow-xl backdrop-blur',
            active.x > MAP_WIDTH * 0.6 ? '-translate-x-full' : '',
            active.y > MAP_HEIGHT * 0.7 ? '-translate-y-full' : '',
          )}
          style={{
            left: `${(active.x / MAP_WIDTH) * 100}%`,
            top: `${(active.y / MAP_HEIGHT) * 100}%`,
            margin: active.x > MAP_WIDTH * 0.6 ? '0 -14px' : '0 14px',
          }}
        >
          <p className="font-display text-base font-semibold leading-tight">{active.name}</p>
          <p className="mb-2 text-[#efe6d0]/70">
            {active.city}, {active.countryName}
          </p>
          <dl className="grid grid-cols-2 gap-x-3 gap-y-1">
            <dt className="text-[#efe6d0]/60">Deposits</dt>
            <dd className="tnum text-right">{usd(active.deposits)}</dd>
            <dt className="text-[#efe6d0]/60">Loans</dt>
            <dd className="tnum text-right">{usd(active.loans)}</dd>
            <dt className="text-[#efe6d0]/60">Customers</dt>
            <dd className="tnum text-right">{count(active.customers)}</dd>
            <dt className="text-[#efe6d0]/60">Churn</dt>
            <dd className="tnum text-right">{pct(active.customers > 0 ? active.churned / active.customers : 0)}</dd>
          </dl>
          <p className="mt-2 text-[10px] uppercase tracking-widest text-[#d8b26a]">Click to focus this branch</p>
        </div>
      ) : null}

      <div className="pointer-events-none absolute bottom-3 left-4 flex items-center gap-3 text-[11px] text-[#efe6d0]/70">
        <span className="flex items-end gap-1" aria-hidden>
          <span className="h-2 w-2 rounded-full bg-[#d8b26a]" />
          <span className="h-3 w-3 rounded-full bg-[#d8b26a]" />
          <span className="h-4.5 w-4.5 rounded-full bg-[#d8b26a]" />
        </span>
        Bubble size: {metric.label.toLowerCase()}
        {metric.key === 'churn' ? ' (warmer is higher)' : ''}
      </div>
    </div>
  );
}
