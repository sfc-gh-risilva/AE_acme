import { AccessPage } from '@/components/pages/access';
import { CustomersPage } from '@/components/pages/customers';
import { GrowthPage } from '@/components/pages/growth';
import { ProtectionPage } from '@/components/pages/protection';
import { RiskPage } from '@/components/pages/risk';
import { ServicePage } from '@/components/pages/service';
import { NetworkPage } from '@/components/pages/network';
import { SummaryPage } from '@/components/pages/summary';
import {
  loadAccess,
  loadCustomers,
  loadGrowth,
  loadNetwork,
  loadProtection,
  loadRisk,
  loadService,
  loadSummary,
  type ChurnDriver,
} from '@/lib/loaders';
import { getClient, getOwner, getScope, getWho, noErrors, viewerCached } from '@/lib/request';
import type { SectionSlug } from '@/lib/sections';

export type BodyProps = {
  slug: SectionSlug;
  requested: number | null;
  months: number;
  driver: ChurnDriver;
  customer: string | null;
  metric: string | undefined;
  fresh: boolean;
  href: (params: Record<string, string | number | null>) => string;
};

/**
 * One section's data and page. Each runs inside its own Suspense boundary, so the frame, the header and a
 * skeleton are already on screen while these queries run. Results are kept per viewer for five minutes.
 */
export async function SectionBody(p: BodyProps) {
  const scope = await getScope(p.requested, p.fresh);
  const opts = { fresh: p.fresh, ok: noErrors };
  const keep = { branch: scope.branch, months: p.months === 12 ? null : p.months };

  switch (p.slug) {
    case 'network': {
      const data = await viewerCached('network', null, (c) => loadNetwork(c), opts);
      return (
        <NetworkPage
          data={data}
          metricKey={p.metric ?? 'deposits'}
          selected={scope.branch}
          hrefForMetric={(m) => p.href({ branch: scope.branch, metric: m === 'deposits' ? null : m })}
          hrefForBranch={(id) => p.href({ branch: id, metric: p.metric && p.metric !== 'deposits' ? p.metric : null })}
        />
      );
    }
    case 'summary': {
      const data = await viewerCached('summary', scope, (c) => loadSummary(c, scope), opts);
      return <SummaryPage data={data} months={p.months} hrefFor={(m) => p.href({ ...keep, months: m === 12 ? null : m })} />;
    }
    case 'growth': {
      const data = await viewerCached('growth', scope, (c) => loadGrowth(c, scope), opts);
      return <GrowthPage data={data} months={p.months} />;
    }
    case 'risk': {
      const data = await viewerCached('risk', scope, (c) => loadRisk(c, scope), opts);
      return <RiskPage data={data} />;
    }
    case 'service': {
      const data = await viewerCached('service', { scope, driver: p.driver }, (c) => loadService(c, scope, p.driver), opts);
      return (
        <ServicePage
          data={data}
          months={p.months}
          driver={p.driver}
          hrefForDriver={(d) => p.href({ ...keep, driver: d === 'inactivity' ? null : d })}
        />
      );
    }
    case 'customers': {
      const data = await viewerCached('customers', { scope, customer: p.customer }, (c) => loadCustomers(c, scope, p.customer), opts);
      return <CustomersPage data={data} customer={p.customer} hrefForCustomer={(id) => p.href({ ...keep, customer: id })} />;
    }
    case 'protection': {
      const who = await getWho();
      const owner = await getOwner();
      const data = await viewerCached('protection', scope, (c) => loadProtection(c, owner, scope), {
        fresh: p.fresh,
        ok: (v) => !v.sampleError,
      });
      return <ProtectionPage data={data} role={who?.role ?? 'unknown'} />;
    }
    case 'access': {
      // Never cached: this page is the live proof of which identity each connection carries.
      const data = await loadAccess(await getClient(), await getOwner());
      return <AccessPage data={data} />;
    }
  }
}
