import { NavLinks } from '@/components/nav-links';
import { SideContext } from '@/components/side-context';
import { ThemeToggle } from '@/components/theme-toggle';
import { Suspense } from 'react';
import type React from 'react';

/** The frame never waits for data, and it stays mounted while the sections change. */
export default function SectionLayout({ children }: { children: React.ReactNode }) {
  return (
    <div className="min-h-screen lg:grid lg:grid-cols-[17rem_1fr]">
      <aside className="bg-ink text-ink-foreground lg:sticky lg:top-0 lg:h-screen lg:overflow-y-auto">
        <div className="ledger-rules flex h-full flex-col gap-6 px-5 py-5 lg:py-8">
          <div className="flex items-center justify-between lg:block">
            <div>
              <p className="font-display text-xl font-semibold leading-tight">ACME</p>
              <p className="text-xs uppercase tracking-[0.18em] text-ink-foreground/70">Executive ledger</p>
            </div>
            <div className="lg:hidden [&_button]:text-ink-foreground">
              <ThemeToggle />
            </div>
          </div>

          <Suspense fallback={<div className="h-10" aria-hidden />}>
            <NavLinks />
          </Suspense>

          <div className="space-y-4 lg:mt-auto">
            <SideContext />
            <div className="hidden lg:block [&_button]:text-ink-foreground">
              <ThemeToggle />
            </div>
          </div>
        </div>
      </aside>
      <main className="min-w-0">{children}</main>
    </div>
  );
}
