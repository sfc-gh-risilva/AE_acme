'use client';

import { Button } from '@/components/ui/button';

export default function ErrorPage({ reset }: { error: Error; reset: () => void }) {
  return (
    <main className="mx-auto max-w-xl px-6 py-24">
      <h1 className="text-3xl">This page could not be opened</h1>
      <p className="mt-3 text-muted-foreground">
        The app could not run your query. This usually means the app owner is missing the caller grants for your role, or
        the session has no signed-in user. The details are in the service logs.
      </p>
      <Button className="mt-6" onClick={reset}>
        Try again
      </Button>
    </main>
  );
}
