import { AskAnalyst } from '@/components/ask-analyst';
import { Button } from '@/components/ui/button';
import { getBranches, getScope } from '@/lib/request';
import { SECTION_ICONS } from '@/lib/section-icons';
import type { Section } from '@/lib/sections';
import { RefreshCw, Sparkles } from 'lucide-react';
import Link from 'next/link';
import { Suspense } from 'react';

async function AskSlot({ section, requested, fresh }: { section: Section; requested: number | null; fresh: boolean }) {
  const [scope, { branches }] = await Promise.all([getScope(requested, fresh), getBranches(fresh)]);
  const label =
    scope.branch === null
      ? `All ${branches.length} visible branches`
      : (branches.find((b) => b.id === scope.branch)?.label ?? `Branch ${scope.branch}`);
  return (
    <AskAnalyst
      key={`${section.slug}-${scope.branch ?? 'all'}`}
      section={section.slug}
      title={section.title}
      views={section.views}
      suggestions={section.suggestions}
      branch={scope.branch}
      scopeLabel={label}
    />
  );
}

export function PageHeader({
  section,
  requested,
  fresh,
  refreshHref,
}: {
  section: Section;
  requested: number | null;
  fresh: boolean;
  refreshHref: string;
}) {
  const Icon = SECTION_ICONS[section.slug];
  return (
    <header className="sticky top-0 z-30 border-b bg-background/90 px-5 py-4 backdrop-blur sm:px-8">
      <div className="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-x-6 gap-y-3">
        <div className="min-w-0">
          <h1 className="flex items-center gap-3 text-2xl font-semibold leading-tight tracking-tight sm:text-3xl">
            <Icon className="h-6 w-6 shrink-0 text-brand" aria-hidden />
            {section.title}
          </h1>
          <p className="mt-1 text-sm text-muted-foreground">{section.lede}</p>
        </div>
        <div className="flex items-center gap-2">
          <Button asChild variant="ghost" size="sm" className="gap-1.5 text-muted-foreground">
            <Link href={refreshHref} scroll={false} title="Results are kept for up to 5 minutes. Reload them now.">
              <RefreshCw className="h-3.5 w-3.5" aria-hidden />
              Refresh
            </Link>
          </Button>
          <Suspense
            fallback={
              <Button disabled className="gap-2">
                <Sparkles className="h-4 w-4" aria-hidden />
                Ask Cortex
              </Button>
            }
          >
            <AskSlot section={section} requested={requested} fresh={fresh} />
          </Suspense>
        </div>
      </div>
    </header>
  );
}
