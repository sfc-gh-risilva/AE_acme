'use client';

import { usePathname, useRouter, useSearchParams } from 'next/navigation';

export function ScopePicker({ branches }: { branches: { id: number; label: string }[] }) {
  const router = useRouter();
  const pathname = usePathname();
  const params = useSearchParams();
  const requested = Number(params.get('branch'));
  const value = params.get('branch') && branches.some((b) => b.id === requested) ? requested : null;

  if (branches.length === 0) return null;
  if (branches.length === 1) {
    return <p className="text-sm text-ink-foreground">{branches[0].label}</p>;
  }

  function change(next: string) {
    const q = new URLSearchParams(params.toString());
    if (next) q.set('branch', next);
    else q.delete('branch');
    q.delete('customer');
    q.delete('fresh');
    router.push(`${pathname}${q.size ? `?${q}` : ''}`);
  }

  return (
    <div>
      <label htmlFor="scope" className="mb-1 block text-xs text-ink-foreground/70">
        Branch ({branches.length} visible to you)
      </label>
      <select
        id="scope"
        value={value === null ? '' : String(value)}
        onChange={(e) => change(e.target.value)}
        className="w-full rounded-md border border-ink-foreground/25 bg-ink-foreground/10 px-2 py-1.5 text-sm text-ink-foreground [&>option]:text-foreground"
      >
        <option value="">All {branches.length} visible branches</option>
        {branches.map((b) => (
          <option key={b.id} value={b.id}>
            {b.label}
          </option>
        ))}
      </select>
    </div>
  );
}
