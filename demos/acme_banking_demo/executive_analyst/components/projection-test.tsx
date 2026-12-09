'use client';

import { Button } from '@/components/ui/button';
import { CheckCircle2, LockOpen, ShieldAlert } from 'lucide-react';
import { useState } from 'react';

type Outcome = { allowed: true } | { allowed: false; message: string };

export function ProjectionTest() {
  const [outcome, setOutcome] = useState<Outcome | null>(null);
  const [busy, setBusy] = useState(false);

  async function run() {
    setBusy(true);
    try {
      const r = await fetch('/api/projection', { method: 'POST' });
      setOutcome((await r.json()) as Outcome);
    } catch {
      setOutcome({ allowed: false, message: 'The connection to the app was lost.' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-3">
      <Button variant="outline" onClick={run} disabled={busy} className="gap-2">
        <LockOpen className="h-4 w-4" aria-hidden />
        {busy ? 'Trying…' : 'Try to read national IDs'}
      </Button>
      <div aria-live="polite">
        {outcome?.allowed === true ? (
          <p className="flex items-start gap-2 text-sm text-success">
            <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
            This role is allowed to read national IDs.
          </p>
        ) : null}
        {outcome?.allowed === false ? (
          <p role="alert" className="flex items-start gap-2 text-sm text-destructive">
            <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
            <span>
              <strong>Blocked.</strong> {outcome.message}
            </span>
          </p>
        ) : null}
      </div>
    </div>
  );
}
