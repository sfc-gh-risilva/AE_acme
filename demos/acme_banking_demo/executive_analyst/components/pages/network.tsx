import { AnimatedNumber } from '@/components/animated-number';
import { DataTable } from '@/components/data-table';
import { Block, Empty, Notice, PanelErrors } from '@/components/ledger';
import { NetworkMap } from '@/components/network-map';
import { count, pct, usd } from '@/lib/fmt';
import type { loadNetwork } from '@/lib/loaders';
import { METRICS, countryTotals, groupValue, metricByKey, rank, type Metric } from '@/lib/network';
import { cn } from '@/lib/utils';
import { Building2, CircleDollarSign, HandCoins, Users, type LucideIcon } from 'lucide-react';
import Link from 'next/link';

type Data = Awaited<ReturnType<typeof loadNetwork>>;

const FORMAT = { usd, pct, count } as const;

function Tile({
  label,
  icon: Icon,
  children,
}: {
  label: string;
  icon: LucideIcon;
  children: React.ReactNode;
}) {
  return (
    <div className="relative min-w-0 overflow-hidden rounded-xl border bg-card p-4 shadow-sm">
      <Icon className="absolute right-3 top-3 h-9 w-9 text-brand/20 sm:h-12 sm:w-12" aria-hidden strokeWidth={1.25} />
      <dt className="pr-9 text-[11px] sm:pr-12 font-medium uppercase tracking-[0.12em] text-muted-foreground">{label}</dt>
      <dd className="font-display mt-2 text-3xl font-semibold leading-none">{children}</dd>
    </div>
  );
}

export function NetworkPage({
  data,
  metricKey,
  selected,
  hrefForMetric,
  hrefForBranch,
}: {
  data: Data;
  metricKey: string;
  selected: number | null;
  hrefForMetric: (key: Metric['key']) => string;
  hrefForBranch: (id: number | null) => string;
}) {
  const metric = metricByKey(metricKey);
  const { branches, countries } = data;
  const scoped = selected === null ? branches : branches.filter((b) => b.id === selected);
  const top = rank(metric, branches, 8);
  const topMax = Math.max(1e-9, ...top.map((b) => metric.value(b)));
  const fmt = FORMAT[metric.unit];
  const totals = countryTotals(metric, branches);
  const branchHref = Object.fromEntries(branches.map((b) => [b.id, hrefForBranch(selected === b.id ? null : b.id)]));
  const sum = (f: (b: (typeof branches)[number]) => number) => scoped.reduce((n, b) => n + f(b), 0);

  if (branches.length === 0) {
    return (
      <>
        <PanelErrors errors={data.errors} />
        <Empty>No branches are visible to this session.</Empty>
      </>
    );
  }

  return (
    <>
      <PanelErrors errors={data.errors} />

      <dl className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Tile label={selected === null ? 'Branches visible' : 'Branch in focus'} icon={Building2}>
          <AnimatedNumber value={scoped.length} unit="count" />
        </Tile>
        <Tile label="Customers" icon={Users}>
          <AnimatedNumber value={sum((b) => b.customers)} unit="count" />
        </Tile>
        <Tile label="Deposits" icon={CircleDollarSign}>
          <AnimatedNumber value={sum((b) => b.deposits)} unit="usd" />
        </Tile>
        <Tile label="Loans outstanding" icon={HandCoins}>
          <AnimatedNumber value={sum((b) => b.loans)} unit="usd" />
        </Tile>
      </dl>

      <section
        aria-labelledby="network-title"
        className="ledger-rules animate-rise grid min-w-0 gap-6 rounded-xl border bg-ink p-4 text-ink-foreground shadow-sm sm:p-6 lg:grid-cols-[minmax(0,27rem)_minmax(0,1fr)] lg:gap-8"
      >
        <div className="min-w-0">
          <NetworkMap
            countries={countries}
            branches={branches}
            metricKey={metric.key}
            selected={selected}
            branchHref={branchHref}
          />
        </div>

        <div className="min-w-0 self-center">
          <h2 id="network-title" className="font-display text-3xl font-semibold leading-tight">
            Where the bank lives
          </h2>
          <p className="mt-1 text-sm text-ink-foreground/70">
            {branches.length} branches in {totals.length} countries. Click a bubble or a name to focus the whole app on
            that branch.
          </p>

          <nav aria-label="Measure shown on the map" className="mt-4 flex flex-wrap gap-1.5 text-xs">
            {METRICS.map((m) => (
              <Link
                key={m.key}
                href={hrefForMetric(m.key)}
                scroll={false}
                aria-current={m.key === metric.key ? 'true' : undefined}
                className={cn(
                  'rounded-full border border-ink-foreground/25 px-3 py-1 transition-colors hover:bg-ink-foreground/10',
                  m.key === metric.key && 'border-brand bg-brand/25 text-ink-foreground',
                )}
              >
                {m.label}
              </Link>
            ))}
          </nav>

          <h3 className="mt-6 text-xs font-medium uppercase tracking-[0.14em] text-ink-foreground/60">
            Top branches by {metric.label.toLowerCase()}
          </h3>
          <ol className="mt-2 space-y-1">
            {top.map((b, i) => (
              <li key={b.id}>
                <Link
                  href={hrefForBranch(selected === b.id ? null : b.id)}
                  scroll={false}
                  className={cn(
                    'grid grid-cols-[1.5rem_minmax(0,1fr)_auto] items-center gap-x-3 gap-y-1.5 rounded-md px-2 py-1.5 transition-colors hover:bg-ink-foreground/10',
                    selected === b.id && 'bg-ink-foreground/12',
                  )}
                >
                  <span className="font-display tnum text-sm text-brand">{i + 1}</span>
                  <span className="truncate text-sm">
                    {b.name}
                    <span className="text-ink-foreground/55"> · {b.city}</span>
                  </span>
                  <span className="tnum text-sm font-medium">{fmt(metric.value(b))}</span>
                  <span className="col-start-2 col-end-4 h-1 overflow-hidden rounded-full bg-ink-foreground/10">
                    <span
                      className="animate-grow-x block h-full rounded-full bg-brand"
                      style={{ width: `${(metric.value(b) / topMax) * 100}%`, animationDelay: `${i * 70}ms` }}
                    />
                  </span>
                </Link>
              </li>
            ))}
          </ol>

          {selected !== null ? (
            <p className="mt-4 text-xs text-ink-foreground/75">
              Everything in the app is now scoped to this branch.{' '}
              <Link href={hrefForBranch(null)} scroll={false} className="text-brand underline underline-offset-2">
                Show all branches
              </Link>
            </p>
          ) : null}
        </div>
      </section>

      <Block title="Countries" note={`Branches, customers and ${metric.label.toLowerCase()}, largest first. Source: DIM_BRANCH.`} delay={80}>
        <DataTable
          caption="Branches, customers and the selected measure by country"
          rows={totals.map((t) => ({ ...t }))}
          columns={[
            { key: 'name', label: 'Country' },
            { key: 'branches', label: 'Branches', kind: 'number', format: count },
            { key: 'customers', label: 'Customers', kind: 'number', format: count },
            { key: 'value', label: metric.label, kind: 'number', format: fmt },
          ]}
        />
      </Block>

      <Notice>
        Branch positions follow their city, with a small offset so branches of one city do not overlap. You see the
        branches your role is allowed to read, so a branch manager&apos;s map shows only their own. Group value:{' '}
        {fmt(groupValue(metric, branches))}.
      </Notice>
    </>
  );
}
