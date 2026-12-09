import { Skeleton } from '@/components/ui/skeleton';

export function TilesSkeleton({ count = 4 }: { count?: number }) {
  return (
    <div className="grid grid-cols-2 gap-3 lg:grid-cols-4" aria-hidden>
      {Array.from({ length: count }, (_, i) => (
        <div key={i} className="rounded-xl border bg-card p-4 shadow-sm">
          <Skeleton className="h-3 w-24" />
          <Skeleton className="mt-3 h-8 w-28" />
        </div>
      ))}
    </div>
  );
}

export function CardSkeleton({ height = 'h-56' }: { height?: string }) {
  return (
    <div className="rounded-xl border bg-card p-5 shadow-sm sm:p-6" aria-hidden>
      <Skeleton className="h-5 w-48" />
      <Skeleton className={`mt-5 w-full ${height}`} />
    </div>
  );
}

/** Shown while a section's queries run: tiles, then two cards. */
export function BodySkeleton() {
  return (
    <div className="space-y-6" role="status" aria-label="Loading">
      <TilesSkeleton />
      <div className="grid gap-6 md:grid-cols-2">
        <CardSkeleton />
        <CardSkeleton />
      </div>
      <CardSkeleton height="h-40" />
    </div>
  );
}
