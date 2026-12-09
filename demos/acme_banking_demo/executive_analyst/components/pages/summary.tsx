import { ColumnChart, TrendChart } from '@/components/charts';
import { COLOR } from '@/lib/chart-colors';
import { AnimatedNumber } from '@/components/animated-number';
import { Block, Empty, Notice, PanelErrors, StatStrip } from '@/components/ledger';
import { formatDate } from '@/lib/format';
import { change, count, monthLabel, pct, signedPct, usd } from '@/lib/fmt';
import type { loadSummary } from '@/lib/loaders';
import { num } from '@/lib/sv';
import { cn } from '@/lib/utils';
import Link from 'next/link';
import type React from 'react';

type Data = Awaited<ReturnType<typeof loadSummary>>;

const WINDOWS = [6, 12, 24, 36];
const BRASS = '#d8b26a';
const SAGE = '#9cc9b4';

export function SummaryPage({ data, months, hrefFor }: { data: Data; months: number; hrefFor: (m: number) => string }) {
  const { trend, snapshot: snap, sla } = data;
  const shown = trend.slice(-months);
  const cur = trend.at(-1);
  const prev = trend.at(-2);

  if (!cur || !prev) {
    return (
      <>
        <PanelErrors errors={data.errors} />
        <Empty>No daily KPIs are recorded for this scope yet.</Empty>
      </>
    );
  }

  const mom = change(cur.REVENUE, prev.REVENUE);
  const yoy = change(cur.REVENUE, cur.REVENUE_PY);
  const volumeMom = change(cur.VOLUME, prev.VOLUME);
  const netFlow = num(cur.NET_FLOW);
  const mix = { fees: num(cur.FEES), 'FX spread': num(cur.FX_SPREAD), 'loan interest': num(cur.LOAN_INTEREST) };
  const mixTotal = Object.values(mix).reduce((a, b) => a + b, 0);
  const top = Object.entries(mix).sort((a, b) => b[1] - a[1])[0];
  const slaNow = sla.at(-1);
  const slaPrev = sla.at(-2);
  const monthKeyNow = String(cur.KPI_MONTH);

  const highlights = [
    `Revenue reached ${usd(cur.REVENUE)} in ${monthLabel(monthKeyNow, true)}${mom !== null ? `, ${signedPct(mom)} on the prior month` : ''}${yoy !== null ? ` and ${signedPct(yoy)} on a year ago.` : '.'}`,
    mixTotal > 0 ? `${top[0].charAt(0).toUpperCase()}${top[0].slice(1)} is the largest revenue source at ${Math.round((top[1] / mixTotal) * 100)}% of the mix.` : null,
    `Customers moved ${usd(Math.abs(netFlow))} of ${netFlow >= 0 ? 'net inflow' : 'net outflow'} in the latest month.`,
    slaNow && slaPrev
      ? `Service levels ${num(slaNow.SLA_MET) >= num(slaPrev.SLA_MET) ? 'improved' : 'slipped'} by ${Math.abs((num(slaNow.SLA_MET) - num(slaPrev.SLA_MET)) * 100).toFixed(1)} percentage points against the prior month.`
      : null,
  ].filter(Boolean) as string[];

  const chartData = shown.map((r) => ({
    month: String(r.KPI_MONTH),
    REVENUE: num(r.REVENUE),
    REVENUE_PY: num(r.REVENUE_PY),
    FEES: num(r.FEES),
    FX_SPREAD: num(r.FX_SPREAD),
    LOAN_INTEREST: num(r.LOAN_INTEREST),
    INFLOW: num(r.INFLOW),
    OUTFLOW: num(r.OUTFLOW),
  }));

  return (
    <>
      <PanelErrors errors={data.errors} />

      <section
        aria-labelledby="hero"
        className="ledger-rules animate-rise rounded-lg bg-ink p-6 text-ink-foreground sm:p-8"
        style={{ '--chart-axis': '#a9b4ac', '--chart-grid': 'rgb(236 228 208 / 0.12)' } as React.CSSProperties}
      >
        <div className="flex flex-wrap items-end justify-between gap-6">
          <div>
            <h2 id="hero" className="text-sm font-normal text-ink-foreground/75">
              Revenue in {monthLabel(monthKeyNow, true)}
            </h2>
            <p className="font-display mt-2 text-6xl font-semibold leading-none sm:text-8xl">
              <AnimatedNumber value={num(cur.REVENUE)} unit="usdPrecise" duration={1400} />
            </p>
            <p className="mt-4 flex flex-wrap gap-x-5 gap-y-1 text-sm">
              <span className={cn(mom !== null && mom < 0 ? 'text-[#f0a090]' : 'text-[#8fd6b0]')}>{signedPct(mom)} vs prior month</span>
              <span className={cn(yoy !== null && yoy < 0 ? 'text-[#f0a090]' : 'text-[#8fd6b0]')}>{signedPct(yoy)} vs a year ago</span>
              <span className="text-ink-foreground/75">Transaction volume {usd(cur.VOLUME)} ({signedPct(volumeMom)})</span>
            </p>
          </div>
          <nav aria-label="Months shown" className="flex gap-1 text-xs">
            {WINDOWS.map((m) => (
              <Link
                key={m}
                href={hrefFor(m)}
                scroll={false}
                aria-current={m === months ? 'true' : undefined}
                className={cn(
                  'rounded-sm border border-ink-foreground/30 px-2.5 py-1 transition-colors hover:bg-ink-foreground/10',
                  m === months && 'border-brand bg-brand/20 text-ink-foreground',
                )}
              >
                {m}m
              </Link>
            ))}
          </nav>
        </div>
        <div className="reveal-x mt-6">
          <TrendChart
            data={chartData}
            onDark
            summary={`Monthly revenue compared with the same month a year earlier, last ${months} months`}
            series={[
              { key: 'REVENUE', label: 'This year', color: BRASS, area: true },
              { key: 'REVENUE_PY', label: 'Prior year', color: SAGE, dashed: true },
            ]}
          />
        </div>
        <p className="mt-2 text-xs text-ink-foreground/70">
          Source: SV_FIN_DAILY_KPIS, USD, calendar months{data.asOf ? `. Data through ${formatDate(data.asOf)}` : ''}.
        </p>
      </section>

      <Block title="Highlights" delay={60}>
        <ul className="max-w-prose list-disc space-y-1.5 pl-5 text-sm leading-relaxed marker:text-brand">
          {highlights.map((h) => (
            <li key={h}>{h}</li>
          ))}
        </ul>
      </Block>

      <Block title="Balance sheet and customers" note="Source: SV_FIN_BRANCH_BUDGET" delay={100}>
        <StatStrip
          stats={[
            { label: 'Customers', value: count(snap.CUSTOMERS) },
            { label: 'Deposits', value: usd(snap.DEPOSITS) },
            { label: 'Loans outstanding', value: usd(snap.LOANS) },
            { label: 'Loan to deposit', value: pct(snap.LOAN_TO_DEPOSIT) },
          ]}
        />
      </Block>

      <Block title="Risk and service" note="Sources: SV_LND_ASSET_QUALITY, SV_RSK_AML_ALERTS, SV_SUP_SLA" delay={140}>
        <StatStrip
          stats={[
            { label: 'SLA met, latest month', value: slaNow ? pct(slaNow.SLA_MET) : '—' },
            { label: 'NPL ratio', value: pct(data.npl) },
            { label: 'Customer churn', value: pct(snap.CHURN) },
            { label: 'Open AML alerts', value: count(data.aml.OPEN_ALERTS) },
          ]}
        />
      </Block>

      <div className="grid gap-6 md:grid-cols-2">
        <Block title="Revenue mix" note="Fees, FX spread and loan interest" delay={180}>
          <ColumnChart
            data={chartData}
            summary="Monthly revenue split into fees, FX spread and loan interest"
            series={[
              { key: 'FEES', label: 'Fees', color: COLOR.one },
              { key: 'FX_SPREAD', label: 'FX spread', color: COLOR.two },
              { key: 'LOAN_INTEREST', label: 'Loan interest', color: COLOR.three },
            ]}
          />
        </Block>
        <Block title="Money in and out" note="Monthly inflows and outflows, USD" delay={220}>
          <ColumnChart
            stacked={false}
            data={chartData}
            summary="Monthly inflows and outflows in USD"
            series={[
              { key: 'INFLOW', label: 'Money in', color: COLOR.one },
              { key: 'OUTFLOW', label: 'Money out', color: COLOR.four },
            ]}
          />
        </Block>
      </div>
      <Notice>Revenue per employee across the scope is {usd(snap.REVENUE_PER_EMPLOYEE)}.</Notice>
    </>
  );
}
