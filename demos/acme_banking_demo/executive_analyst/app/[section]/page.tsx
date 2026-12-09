import { SectionBody } from '@/components/bodies';
import { PageHeader } from '@/components/page-header';
import { BodySkeleton } from '@/components/skeletons';
import { CHURN_DRIVERS, type ChurnDriver } from '@/lib/loaders';
import { findSection } from '@/lib/sections';
import { notFound } from 'next/navigation';
import { Suspense } from 'react';

export const dynamic = 'force-dynamic';

const MONTH_CHOICES = [6, 12, 24, 36];

type Search = Record<string, string | string[] | undefined>;
const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

export default async function SectionPage({
  params,
  searchParams,
}: {
  params: Promise<{ section: string }>;
  searchParams: Promise<Search>;
}) {
  const { section: slug } = await params;
  const section = findSection(slug);
  if (!section) notFound();
  const sp = await searchParams;

  const branchText = one(sp.branch);
  const branchNumber = Number(branchText);
  const requested = branchText && Number.isInteger(branchNumber) ? branchNumber : null;
  const monthsNumber = Number(one(sp.months));
  const months = MONTH_CHOICES.includes(monthsNumber) ? monthsNumber : 12;
  const driverText = one(sp.driver) as ChurnDriver;
  const driver: ChurnDriver = driverText in CHURN_DRIVERS ? driverText : 'inactivity';
  const customerText = one(sp.customer);
  const customer = customerText && /^[\w-]{1,40}$/.test(customerText) ? customerText : null;
  const metric = one(sp.metric);
  const fresh = Boolean(one(sp.fresh));

  const href = (extra: Record<string, string | number | null>) => {
    const q = new URLSearchParams();
    for (const [k, v] of Object.entries(extra)) if (v !== null && v !== '') q.set(k, String(v));
    return `/${slug}${q.size ? `?${q}` : ''}`;
  };
  const current = new URLSearchParams();
  if (requested !== null) current.set('branch', String(requested));
  if (months !== 12) current.set('months', String(months));
  if (driver !== 'inactivity') current.set('driver', driver);
  if (customer) current.set('customer', customer);
  if (metric) current.set('metric', metric);
  current.set('fresh', String(Date.now()));

  return (
    <>
      <PageHeader section={section} requested={requested} fresh={fresh} refreshHref={`/${slug}?${current}`} />
      <div className="mx-auto max-w-6xl space-y-6 px-5 py-6 sm:px-8">
        <Suspense key={`${slug}|${requested}|${months}|${driver}|${customer}|${metric}|${fresh}`} fallback={<BodySkeleton />}>
          <div className="space-y-6">
            <SectionBody
              slug={section.slug}
              requested={requested}
              months={months}
              driver={driver}
              customer={customer}
              metric={metric}
              fresh={fresh}
              href={href}
            />
          </div>
        </Suspense>
      </div>
    </>
  );
}
