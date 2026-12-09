'use client';

import { ChartTooltip, formatTick } from '@/components/chart-utils';
import { monthLabel } from '@/lib/fmt';
import {
  Area,
  Bar,
  BarChart,
  CartesianGrid,
  ComposedChart,
  Legend,
  Line,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts';
import { useEffect, useState } from 'react';


/**
 * SVG attributes cannot hold var(--token), so charts read the theme's real colours from the page and
 * read them again when the theme class on <html> changes.
 */
const FALLBACK: Record<string, string> = {
  '--chart-1': '#1f4d3b', '--chart-2': '#b07d2b', '--chart-3': '#7a8f86', '--chart-4': '#8c3b2e',
  '--chart-5': '#3e6c8a', '--chart-grid': '#e1d9c4', '--chart-axis': '#66706a',
};

function readTheme(): Record<string, string> {
  const style = getComputedStyle(document.documentElement);
  return Object.fromEntries(
    Object.keys(FALLBACK).map((k) => [k, style.getPropertyValue(k).trim() || FALLBACK[k]]),
  );
}

function useTheme() {
  const [theme, setTheme] = useState(FALLBACK);
  useEffect(() => {
    setTheme(readTheme());
    const observer = new MutationObserver(() => setTheme(readTheme()));
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
    return () => observer.disconnect();
  }, []);
  const color = (value: string) => {
    const m = value.match(/^var\((--[\w-]+)\)$/);
    return m ? (theme[m[1]] ?? value) : value;
  };
  return { theme, color, tick: { fill: theme['--chart-axis'], fontSize: 12 } };
}

export type SeriesDef = { key: string; label: string; color: string; dashed?: boolean; area?: boolean };

type Datum = Record<string, string | number | null>;

const percentTick = (v: number) => `${Math.round(v * 100)}%`;

/** Monthly lines, optionally with a filled series. x values are "YYYY-MM" under the key `month`. */
export function TrendChart({
  data,
  series,
  percent = false,
  onDark = false,
  height = 280,
  summary,
}: {
  data: Datum[];
  series: SeriesDef[];
  percent?: boolean;
  /** Draw on a dark panel whatever the page theme is. */
  onDark?: boolean;
  height?: number;
  summary: string;
}) {
  const tick = percent ? percentTick : formatTick;
  const themed = useTheme();
  const { color } = themed;
  const theme = onDark ? { ...themed.theme, '--chart-grid': 'rgb(236 228 208 / 0.12)' } : themed.theme;
  const axis = onDark ? { fill: '#a9b4ac', fontSize: 12 } : themed.tick;
  return (
    <div role="img" aria-label={summary} style={{ height }}>
      <ResponsiveContainer width="100%" height="100%">
        <ComposedChart data={data} margin={{ top: 8, right: 8, bottom: 0, left: 0 }}>
          <defs>
            {series.map((s) => (
              <linearGradient key={s.key} id={`fill-${s.key}`} x1="0" y1="0" x2="0" y2="1">
                <stop offset="0%" stopColor={color(s.color)} stopOpacity={0.28} />
                <stop offset="100%" stopColor={color(s.color)} stopOpacity={0} />
              </linearGradient>
            ))}
          </defs>
          <CartesianGrid stroke={theme['--chart-grid']} vertical={false} />
          <XAxis
            dataKey="month"
            tick={axis}
            axisLine={false}
            tickLine={false}
            tickFormatter={(v: string) => monthLabel(v)}
            minTickGap={24}
          />
          <YAxis tick={axis} axisLine={false} tickLine={false} width={52} tickFormatter={tick} />
          <Tooltip
            content={<ChartTooltip />}
            labelFormatter={(v: unknown) => monthLabel(String(v), true)}
          />
          {series.length > 1 ? <Legend iconType="plainline" wrapperStyle={{ fontSize: 12 }} /> : null}
          {series.map((s) =>
            s.area ? (
              <Area
                key={s.key}
                type="monotone"
                dataKey={s.key}
                name={s.label}
                stroke={color(s.color)}
                strokeWidth={2.5}
                fill={`url(#fill-${s.key})`}
                isAnimationActive={false}
                dot={false}
              />
            ) : (
              <Line
                key={s.key}
                type="monotone"
                dataKey={s.key}
                name={s.label}
                stroke={color(s.color)}
                strokeWidth={2}
                strokeDasharray={s.dashed ? '5 4' : undefined}
                isAnimationActive={false}
                dot={false}
              />
            ),
          )}
        </ComposedChart>
      </ResponsiveContainer>
    </div>
  );
}

/** Monthly columns, stacked or side by side. */
export function ColumnChart({
  data,
  series,
  stacked = true,
  height = 260,
  summary,
}: {
  data: Datum[];
  series: SeriesDef[];
  stacked?: boolean;
  height?: number;
  summary: string;
}) {
  const { theme, color, tick: axis } = useTheme();
  return (
    <div role="img" aria-label={summary} style={{ height }}>
      <ResponsiveContainer width="100%" height="100%">
        <BarChart data={data} margin={{ top: 8, right: 8, bottom: 0, left: 0 }}>
          <CartesianGrid stroke={theme['--chart-grid']} vertical={false} />
          <XAxis
            dataKey="month"
            tick={axis}
            axisLine={false}
            tickLine={false}
            tickFormatter={(v: string) => monthLabel(v)}
            minTickGap={24}
          />
          <YAxis tick={axis} axisLine={false} tickLine={false} width={52} tickFormatter={formatTick} />
          <Tooltip
            content={<ChartTooltip />}
            labelFormatter={(v: unknown) => monthLabel(String(v), true)}
            cursor={{ fill: 'var(--accent)', opacity: 0.5 }}
          />
          <Legend iconType="square" wrapperStyle={{ fontSize: 12 }} />
          {series.map((s) => (
            <Bar
              key={s.key}
              dataKey={s.key}
              name={s.label}
              fill={color(s.color)}
              stackId={stacked ? 'a' : undefined}
              isAnimationActive={false}
              radius={stacked ? 0 : [2, 2, 0, 0]}
            />
          ))}
        </BarChart>
      </ResponsiveContainer>
    </div>
  );
}
