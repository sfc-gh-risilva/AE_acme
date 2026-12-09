'use client';

import { SECTIONS } from '@/lib/sections';
import { SECTION_ICONS } from '@/lib/section-icons';
import { cn } from '@/lib/utils';
import Link from 'next/link';
import { useParams, useSearchParams } from 'next/navigation';

/** Section links that keep the branch scope. Client-side so the sidebar never re-renders on navigation. */
export function NavLinks() {
  const { section } = useParams<{ section?: string }>();
  const params = useSearchParams();
  const branch = params.get('branch');
  const query = branch ? `?branch=${encodeURIComponent(branch)}` : '';

  return (
    <nav aria-label="Sections" className="-mx-1 flex gap-1 overflow-x-auto pb-1 lg:flex-col lg:overflow-visible">
      {SECTIONS.map((s) => {
        const Icon = SECTION_ICONS[s.slug];
        const active = s.slug === section;
        return (
          <Link
            key={s.slug}
            href={`/${s.slug}${query}`}
            aria-current={active ? 'page' : undefined}
            className={cn(
              'flex shrink-0 items-center gap-3 whitespace-nowrap rounded-md px-3 py-2 text-sm transition-colors',
              active
                ? 'bg-ink-foreground/12 text-ink-foreground shadow-[inset_2px_0_0_var(--brand)]'
                : 'text-ink-foreground/75 hover:bg-ink-foreground/8 hover:text-ink-foreground',
            )}
          >
            <Icon className={cn('h-4 w-4', active ? 'text-brand' : 'opacity-80')} aria-hidden />
            {s.title}
          </Link>
        );
      })}
    </nav>
  );
}
