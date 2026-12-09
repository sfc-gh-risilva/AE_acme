import { ScopePicker } from '@/components/scope-picker';
import { Skeleton } from '@/components/ui/skeleton';
import { getBranches, getWho } from '@/lib/request';
import { ShieldCheck, TriangleAlert } from 'lucide-react';
import { Suspense } from 'react';

async function Context() {
  const [who, { branches }] = await Promise.all([getWho(), getBranches(false)]);
  return (
    <div className="space-y-4">
      {branches.length === 0 ? (
        <p className="flex items-start gap-2 text-xs text-[#f2c26b]" role="alert">
          <TriangleAlert className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
          Nothing is mapped to you: no branch is visible to this session.
        </p>
      ) : (
        <ScopePicker branches={branches} />
      )}
      {who ? (
        <p className="flex items-start gap-2 text-xs text-ink-foreground/75">
          <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-brand" aria-hidden />
          <span>
            <span className="block text-ink-foreground">{who.user}</span>
            Role {who.role}. Queries run with your rights, so you only read what the policies allow.
          </span>
        </p>
      ) : null}
    </div>
  );
}

/** Scope and identity load on their own, so the sidebar and page frame appear at once. */
export function SideContext() {
  return (
    <Suspense
      fallback={
        <div className="space-y-3" aria-hidden>
          <Skeleton className="h-8 w-full bg-ink-foreground/10" />
          <Skeleton className="h-10 w-full bg-ink-foreground/10" />
        </div>
      }
    >
      <Context />
    </Suspense>
  );
}
