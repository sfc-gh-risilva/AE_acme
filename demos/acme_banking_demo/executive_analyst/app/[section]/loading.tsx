import { BodySkeleton } from '@/components/skeletons';
import { Skeleton } from '@/components/ui/skeleton';

/** Shown at once when a section is opened, before its page has rendered. */
export default function Loading() {
  return (
    <>
      <div className="border-b px-5 py-4 sm:px-8" aria-hidden>
        <div className="mx-auto max-w-6xl space-y-2">
          <Skeleton className="h-8 w-64" />
          <Skeleton className="h-4 w-80" />
        </div>
      </div>
      <div className="mx-auto max-w-6xl space-y-6 px-5 py-6 sm:px-8">
        <BodySkeleton />
      </div>
    </>
  );
}
