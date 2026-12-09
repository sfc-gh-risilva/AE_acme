import { Block, Empty, HBars, PanelErrors, StatStrip } from '@/components/ledger';
import { count, pct, usd } from '@/lib/fmt';
import type { loadRisk } from '@/lib/loaders';
import { num } from '@/lib/sv';

type Data = Awaited<ReturnType<typeof loadRisk>>;

export function RiskPage({ data }: { data: Data }) {
  const c = data.compliance;
  return (
    <>
      <PanelErrors errors={data.errors} />
      <Block title="Credit and compliance indicators" note="Sources: SV_LND_ASSET_QUALITY, SV_LND_REPAYMENT, SV_RSK_COMPLIANCE_MART">
        <StatStrip
          stats={[
            { label: 'NPL ratio', value: pct(data.npl) },
            { label: 'Late payment rate', value: pct(data.lateRate) },
            { label: 'KYC reviews not passed', value: pct(c.KYC_FAIL_RATE) },
            { label: 'Complaints escalated', value: pct(c.ESCALATION_RATE) },
          ]}
        />
      </Block>

      <div className="grid gap-6 md:grid-cols-2">
        <Block title="NPL ratio by origination year" note="A vintage view: the year is when the loan was originated." delay={60}>
          {data.quality.length === 0 ? (
            <Empty>No loans for this scope.</Empty>
          ) : (
            <HBars
              series={['NPL ratio']}
              format={(n) => pct(n)}
              summary="Non-performing loan ratio by loan origination year"
              data={data.quality.map((r) => ({ label: String(r.ORIGINATION_YEAR), values: [num(r.NPL_RATIO)] }))}
            />
          )}
        </Block>
        <Block title="Default rate by credit band" note="Share of borrowers with a non-performing loan." delay={100}>
          {data.credit.length === 0 ? (
            <Empty>No borrowers for this scope.</Empty>
          ) : (
            <HBars
              series={['Default rate']}
              format={(n) => pct(n)}
              summary="Share of borrowers with a non-performing loan, by credit band"
              data={data.credit.map((r) => ({ label: String(r.CREDIT_BAND), values: [num(r.DEFAULT_RATE)] }))}
            />
          )}
        </Block>
        <Block title="Repayment timeliness" note="Number of loan payments by delinquency bucket." delay={140}>
          {data.delinquency.length === 0 ? (
            <Empty>No loan payments for this scope.</Empty>
          ) : (
            <HBars
              series={['Payments']}
              format={count}
              summary="Number of loan payments by delinquency bucket"
              data={data.delinquency.map((r) => ({ label: String(r.DELINQUENCY_BUCKET), values: [num(r.PAYMENTS)] }))}
            />
          )}
        </Block>
        <Block title="AML alerts by rule" note={`Open alerts are still under review. Complaints on record: ${count(c.COMPLAINTS)}.`} delay={180}>
          {data.aml.length === 0 ? (
            <Empty>No AML alerts for this scope.</Empty>
          ) : (
            <HBars
              series={['All alerts', 'Still open']}
              format={count}
              summary="AML alerts and open alerts by detection rule"
              data={data.aml.map((r) => ({ label: String(r.RULE_CODE), values: [num(r.ALERTS), num(r.OPEN_ALERTS)] }))}
            />
          )}
        </Block>
      </div>
      <p className="text-xs text-muted-foreground">Defaulted exposure sits in SV_RSK_CREDIT_RISK; ask Cortex Analyst for the amount by band ({usd(data.credit.reduce((a, r) => a + num(r.EXPOSURE), 0))} in scope).</p>
    </>
  );
}
