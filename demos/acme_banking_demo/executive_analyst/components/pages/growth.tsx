import { TrendChart } from '@/components/charts';
import { COLOR } from '@/lib/chart-colors';
import { Block, Empty, HBars, PanelErrors, StatStrip } from '@/components/ledger';
import { count, pct, usd } from '@/lib/fmt';
import type { loadGrowth } from '@/lib/loaders';
import { num } from '@/lib/sv';

type Data = Awaited<ReturnType<typeof loadGrowth>>;

export function GrowthPage({ data, months }: { data: Data; months: number }) {
  const sum = (key: string) => data.pipeline.reduce((a, r) => a + num(r[key]), 0);
  const bestWin = Math.max(0, ...data.pipeline.map((r) => num(r.WIN_RATE)).filter(Number.isFinite));
  const cards = data.cards.slice(-months).map((r) => ({ month: String(r.TXN_MONTH), SPEND: num(r.SPEND) }));
  const approval = data.cards.at(-1)?.APPROVAL_RATE;

  return (
    <>
      <PanelErrors errors={data.errors} />
      <div className="grid gap-6 md:grid-cols-2">
        <Block title="Channel mix by volume" note="Source: SV_FIN_TRANSACTIONS, USD">
          {data.channels.length === 0 ? (
            <Empty>No transactions for this scope.</Empty>
          ) : (
            <HBars
              series={['Volume']}
              format={usd}
              summary="Transaction volume by channel"
              data={data.channels.map((r) => ({ label: String(r.CHANNEL), values: [num(r.VOLUME)] }))}
            />
          )}
        </Block>
        <Block title="Volume by product family" note="Source: SV_FIN_TRANSACTIONS, USD" delay={60}>
          {data.families.length === 0 ? (
            <Empty>No transactions for this scope.</Empty>
          ) : (
            <HBars
              series={['Volume']}
              format={usd}
              summary="Transaction volume by product family"
              data={data.families.map((r) => ({ label: String(r.PRODUCT_FAMILY), values: [num(r.VOLUME)] }))}
            />
          )}
        </Block>
      </div>

      <Block title="Sales pipeline" note="Open, weighted and won by product family. Source: SV_SLS_PIPELINE" delay={100}>
        {data.pipeline.length === 0 ? (
          <Empty>No sales pipeline is recorded for this scope.</Empty>
        ) : (
          <div className="space-y-8">
            <StatStrip
              stats={[
                { label: 'Open pipeline', value: usd(sum('OPEN_PIPELINE')) },
                { label: 'Weighted pipeline', value: usd(sum('WEIGHTED')) },
                { label: 'Won to date', value: usd(sum('WON')) },
                { label: 'Best win rate', value: pct(bestWin) },
              ]}
            />
            <HBars
              series={['Open', 'Weighted', 'Won']}
              format={usd}
              summary="Open, weighted and won pipeline by product family"
              data={data.pipeline.map((r) => ({
                label: String(r.PRODUCT_FAMILY),
                values: [num(r.OPEN_PIPELINE), num(r.WEIGHTED), num(r.WON)],
              }))}
            />
          </div>
        )}
      </Block>

      <div className="grid gap-6 md:grid-cols-2">
        <Block title="Card spend" note={`Approved spend by month. Approval rate, latest month: ${pct(approval)}. Source: SV_CRD_SPEND`} delay={140}>
          {cards.length === 0 ? (
            <Empty>No card activity for this scope.</Empty>
          ) : (
            <TrendChart
              data={cards}
              summary="Monthly approved card spend"
              series={[{ key: 'SPEND', label: 'Approved spend', color: COLOR.one, area: true }]}
            />
          )}
        </Block>
        <Block title="Top merchant categories" note="Approved card spend, USD" delay={180}>
          {data.merchants.length === 0 ? (
            <Empty>No card activity for this scope.</Empty>
          ) : (
            <HBars
              series={['Spend']}
              format={usd}
              summary="Approved card spend by merchant category"
              data={data.merchants.map((r) => ({ label: String(r.MERCHANT_CATEGORY), values: [num(r.SPEND)] }))}
            />
          )}
        </Block>
      </div>
      <p className="text-xs text-muted-foreground">{count(data.channels.length)} channels, {count(data.families.length)} product families in scope.</p>
    </>
  );
}
