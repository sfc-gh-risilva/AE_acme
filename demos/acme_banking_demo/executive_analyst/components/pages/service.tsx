import { TrendChart } from '@/components/charts';
import { COLOR } from '@/lib/chart-colors';
import { DataTable } from '@/components/data-table';
import { Block, Empty, HBars, PanelErrors, StatStrip } from '@/components/ledger';
import { count, pct } from '@/lib/fmt';
import { CHURN_DRIVERS, type ChurnDriver, type loadService } from '@/lib/loaders';
import { num } from '@/lib/sv';
import { cn } from '@/lib/utils';
import Link from 'next/link';
import { usd } from '@/lib/fmt';

type Data = Awaited<ReturnType<typeof loadService>>;

export function ServicePage({
  data,
  months,
  driver,
  hrefForDriver,
}: {
  data: Data;
  months: number;
  driver: ChurnDriver;
  hrefForDriver: (d: ChurnDriver) => string;
}) {
  const last = data.sla.at(-1);
  const handling = last ? num(last.HANDLING_MINUTES) / 60 : Number.NaN;
  const trend = data.sla.slice(-months).map((r) => ({ month: String(r.OPENED_MONTH), SLA_MET: num(r.SLA_MET) }));
  const label = CHURN_DRIVERS[driver].label;

  return (
    <>
      <PanelErrors errors={data.errors} />
      <Block title="Service levels" note="Sources: SV_SUP_SLA, SV_SUP_BACKLOG">
        <StatStrip
          stats={[
            { label: 'SLA met, latest month', value: last ? pct(last.SLA_MET) : '—' },
            { label: 'Average handling time', value: Number.isNaN(handling) ? '—' : `${handling.toFixed(1)} h` },
            { label: 'Open tickets', value: count(data.openNow.OPEN_TICKETS) },
            { label: 'Open over 30 days', value: count(data.openNow.OVER_30), tone: num(data.openNow.OVER_30) > 0 ? 'bad' : undefined },
          ]}
        />
      </Block>

      <div className="grid gap-6 md:grid-cols-2">
        <Block title="SLA met rate" note="Share of tickets that met the SLA each month" delay={60}>
          {trend.length === 0 ? (
            <Empty>No tickets for this scope.</Empty>
          ) : (
            <TrendChart
              percent
              data={trend}
              summary="Share of tickets that met the SLA each month"
              series={[{ key: 'SLA_MET', label: 'SLA met', color: COLOR.one, area: true }]}
            />
          )}
        </Block>
        <Block title="Open ticket age" note="Open tickets by age band" delay={100}>
          {data.backlog.length === 0 ? (
            <Empty>No open tickets for this scope.</Empty>
          ) : (
            <HBars
              series={['Open tickets']}
              format={count}
              summary="Open tickets by age band"
              data={data.backlog.map((r) => ({ label: String(r.TICKET_AGE_BAND), values: [num(r.OPEN_TICKETS)] }))}
            />
          )}
        </Block>
      </div>

      <Block title="Churn" note="Churned: closed, or no transaction in 365 days. At risk: 180 to 365 days. Source: SV_CUS_CHURN" delay={140}>
        <nav aria-label="Churn driver" className="mb-5 flex flex-wrap gap-1.5 text-sm">
          {(Object.keys(CHURN_DRIVERS) as ChurnDriver[]).map((d) => (
            <Link
              key={d}
              href={hrefForDriver(d)}
              scroll={false}
              aria-current={d === driver ? 'true' : undefined}
              className={cn(
                'rounded-full border px-3 py-1 transition-colors hover:bg-accent',
                d === driver && 'border-primary bg-primary text-primary-foreground hover:bg-primary',
              )}
            >
              {CHURN_DRIVERS[d].label}
            </Link>
          ))}
        </nav>
        <div className="grid gap-6 md:grid-cols-2">
          <div>
            <h3 className="mb-3 text-base">Churn rate by {label.toLowerCase()}</h3>
            {data.churn.length === 0 ? (
              <Empty>No customers for this scope.</Empty>
            ) : (
              <HBars
                series={['Churn rate']}
                format={(n) => pct(n)}
                summary={`Share of customers that churned, by ${label.toLowerCase()}`}
                data={data.churn.map((r) => ({ label: String(r.DRIVER), values: [num(r.CHURN_RATE)] }))}
              />
            )}
          </div>
          <div>
            <h3 className="mb-3 text-base">Customers at risk by segment</h3>
            {data.segments.length === 0 ? (
              <Empty>No customers for this scope.</Empty>
            ) : (
              <DataTable
                caption="Customers and deposits at risk by segment"
                rows={data.segments}
                columns={[
                  { key: 'SEGMENT', label: 'Segment' },
                  { key: 'CUSTOMERS', label: 'Customers', kind: 'number', format: count },
                  { key: 'CHURN_RATE', label: 'Churn rate', kind: 'number', format: (v) => pct(v) },
                  { key: 'AT_RISK', label: 'At risk', kind: 'number', format: count },
                  { key: 'DEPOSITS_AT_RISK', label: 'Deposits at risk', kind: 'number', format: usd },
                ]}
              />
            )}
          </div>
        </div>
      </Block>
    </>
  );
}
