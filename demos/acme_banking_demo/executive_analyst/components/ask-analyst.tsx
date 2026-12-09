'use client';

import { TrendChart } from '@/components/charts';
import { COLOR } from '@/lib/chart-colors';
import { HBars } from '@/components/ledger';
import { Button } from '@/components/ui/button';
import { Sheet, SheetContent, SheetDescription, SheetTitle, SheetTrigger } from '@/components/ui/sheet';
import { formatNumber } from '@/lib/format';
import { monthKey } from '@/lib/fmt';
import { cn } from '@/lib/utils';
import type { AnalystContent, AnalystMessage, AnalystReply, SqlResult } from '@/lib/analyst';
import { AlertTriangle, ArrowUp, ChevronDown, Loader2, Sparkles } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';

type Entry =
  | { kind: 'user'; text: string }
  | { kind: 'analyst'; content: AnalystContent[]; results: SqlResult[]; requestId: string | null }
  | { kind: 'error'; error: string; hint?: string };

function toApi(entries: Entry[]): AnalystMessage[] {
  const out: AnalystMessage[] = [];
  for (const e of entries) {
    if (e.kind === 'user') out.push({ role: 'user', content: [{ type: 'text', text: e.text }] });
    if (e.kind === 'analyst') {
      const content = e.content.filter((c) => c.type === 'text' || c.type === 'sql');
      if (content.length) out.push({ role: 'analyst', content });
    }
  }
  return out;
}

const prettyColumn = (name: string) => {
  const t = name.replace(/_/g, ' ').toLowerCase();
  return t.charAt(0).toUpperCase() + t.slice(1);
};

const isNumber = (v: unknown) => v !== null && v !== '' && v !== undefined && Number.isFinite(Number(v));

function cellText(value: unknown): string {
  if (value === null || value === undefined) return '—';
  if (typeof value === 'boolean') return value ? 'Yes' : 'No';
  if (isNumber(value) && typeof value !== 'string') return formatNumber(value);
  if (typeof value === 'string' && /^-?\d+(\.\d+)?$/.test(value)) return formatNumber(value);
  return String(value);
}

/** Chart the result when its shape is plain: a label or month column and one number. */
function ResultChart({ result }: { result: SqlResult }) {
  const { columns, rows } = result;
  if (columns.length < 2 || rows.length < 2 || rows.length > 40) return null;
  const [labelCol, ...rest] = columns;
  const valueCols = rest.filter((c) => rows.every((r) => r[c] === null || isNumber(r[c])));
  if (valueCols.length === 0 || valueCols.length > 3) return null;
  const summary = `${valueCols.map(prettyColumn).join(', ')} by ${prettyColumn(labelCol)}`;

  const months = rows.map((r) => monthKey(r[labelCol]));
  if (/date|month|day|week|year|period/i.test(labelCol) && months.every(Boolean) && new Set(months).size === months.length) {
    const palette = [COLOR.one, COLOR.two, COLOR.three];
    return (
      <TrendChart
        height={200}
        summary={summary}
        data={rows.map((r, i) => ({ month: months[i], ...Object.fromEntries(valueCols.map((c) => [c, Number(r[c])])) }))}
        series={valueCols.map((c, i) => ({ key: c, label: prettyColumn(c), color: palette[i], area: i === 0 }))}
      />
    );
  }
  return (
    <HBars
      summary={summary}
      series={valueCols.map(prettyColumn)}
      format={(n) => formatNumber(n, Math.abs(n) < 10 ? 3 : 0)}
      data={rows.map((r) => ({ label: String(r[labelCol] ?? '—'), values: valueCols.map((c) => Number(r[c])) }))}
    />
  );
}

function ResultView({ result }: { result: SqlResult }) {
  if (result.error) {
    return (
      <p role="alert" className="flex items-start gap-2 text-sm text-destructive">
        <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
        {result.error}
      </p>
    );
  }
  if (result.rows.length === 0) {
    return <p className="text-sm text-muted-foreground">The query returned no rows for what you are allowed to see.</p>;
  }
  const shown = result.rows.slice(0, 50);
  return (
    <div className="space-y-4">
      <ResultChart result={result} />
      <div className="max-h-72 overflow-auto rounded-sm border">
        <table className="w-full text-xs">
          <caption className="sr-only">Query result</caption>
          <thead className="sticky top-0 bg-secondary text-left">
            <tr>
              {result.columns.map((c) => (
                <th key={c} scope="col" className="whitespace-nowrap px-2 py-1.5 font-medium">
                  {prettyColumn(c)}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {shown.map((r, i) => (
              <tr key={i} className="border-t">
                {result.columns.map((c) => (
                  <td key={c} className={cn('whitespace-nowrap px-2 py-1', isNumber(r[c]) && 'tnum text-right')}>
                    {cellText(r[c])}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="text-xs text-muted-foreground">
        {result.rows.length > shown.length ? `Showing ${shown.length} of ${result.rows.length} rows. ` : `${result.rows.length} rows. `}
        {result.truncated ? 'The result was cut at 500 rows.' : ''}
      </p>
    </div>
  );
}

function AnalystTurn({ entry, onAsk }: { entry: Extract<Entry, { kind: 'analyst' }>; onAsk: (q: string) => void }) {
  let sqlIndex = 0;
  return (
    <div className="space-y-3">
      {entry.content.map((block, i) => {
        if (block.type === 'text') {
          return (
            <p key={i} className="whitespace-pre-wrap text-sm leading-relaxed">
              {block.text}
            </p>
          );
        }
        if (block.type === 'suggestions') {
          return (
            <div key={i} className="flex flex-wrap gap-2">
              {block.suggestions.map((s) => (
                <button
                  key={s}
                  type="button"
                  onClick={() => onAsk(s)}
                  className="rounded-full border px-3 py-1 text-left text-xs transition-colors hover:bg-accent"
                >
                  {s}
                </button>
              ))}
            </div>
          );
        }
        const result = entry.results[sqlIndex++];
        return (
          <div key={i} className="space-y-3">
            {result ? <ResultView result={result} /> : null}
            <details className="group text-xs">
              <summary className="flex cursor-pointer list-none items-center gap-1 text-muted-foreground hover:text-foreground">
                <ChevronDown className="h-3 w-3 transition-transform group-open:rotate-180" aria-hidden />
                SQL that produced this answer
              </summary>
              <pre className="mt-2 max-h-48 overflow-auto whitespace-pre-wrap rounded-sm bg-ink p-3 font-mono text-[11px] leading-relaxed text-ink-foreground">
                {block.statement}
              </pre>
            </details>
          </div>
        );
      })}
    </div>
  );
}

export function AskAnalyst({
  section,
  title,
  views,
  suggestions,
  branch,
  scopeLabel,
}: {
  section: string;
  title: string;
  views: string[];
  suggestions: string[];
  branch: number | null;
  scopeLabel: string;
}) {
  const [entries, setEntries] = useState<Entry[]>([]);
  const [draft, setDraft] = useState('');
  const [busy, setBusy] = useState(false);
  const [open, setOpen] = useState(false);
  const end = useRef<HTMLDivElement>(null);

  useEffect(() => {
    end.current?.scrollIntoView({ behavior: 'smooth', block: 'end' });
  }, [entries, busy]);

  async function ask(question: string) {
    const text = question.trim();
    if (!text || busy) return;
    const next: Entry[] = [...entries, { kind: 'user', text }];
    setEntries(next);
    setDraft('');
    setBusy(true);
    try {
      const response = await fetch('/api/analyst', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ section, branch, messages: toApi(next).slice(-19) }),
      });
      const body = await response.json();
      if (!response.ok) {
        setEntries([...next, { kind: 'error', error: body.error ?? 'The question could not be answered.', hint: body.hint }]);
      } else {
        const reply = body as AnalystReply;
        setEntries([...next, { kind: 'analyst', content: reply.content, results: reply.results, requestId: reply.requestId }]);
      }
    } catch {
      setEntries([...next, { kind: 'error', error: 'The connection to the app was lost. Try again.' }]);
    } finally {
      setBusy(false);
    }
  }

  return (
    <Sheet open={open} onOpenChange={setOpen}>
      <SheetTrigger asChild>
        <Button className="gap-2 shadow-sm">
          <Sparkles className="h-4 w-4" aria-hidden />
          <span className="hidden sm:inline">Ask Cortex about {title}</span>
          <span className="sm:hidden">Ask Cortex</span>
        </Button>
      </SheetTrigger>
      <SheetContent className="flex w-full flex-col gap-0 bg-background p-0 sm:max-w-xl">
        <div className="ledger-rules bg-ink px-6 pb-5 pt-6 text-ink-foreground">
          <SheetTitle className="font-display text-2xl font-medium text-ink-foreground">Ask the ledger</SheetTitle>
          <SheetDescription className="mt-1 text-sm text-ink-foreground/75">
            {title}. Answers use {views.length === 1 ? 'this semantic view' : 'these semantic views'} and respect what your role may read.
          </SheetDescription>
          <p className="mt-3 flex flex-wrap gap-1.5">
            <span className="rounded-sm border border-ink-foreground/30 px-2 py-0.5 text-[11px]">{scopeLabel}</span>
            {views.map((v) => (
              <span key={v} className="rounded-sm bg-ink-foreground/10 px-2 py-0.5 font-mono text-[11px]">
                {v}
              </span>
            ))}
          </p>
        </div>

        <div className="flex-1 space-y-6 overflow-y-auto px-6 py-5" aria-live="polite">
          {entries.length === 0 ? (
            <div className="space-y-3">
              <p className="text-sm text-muted-foreground">Ask in plain language. Try one of these:</p>
              <ul className="space-y-2">
                {suggestions.map((s) => (
                  <li key={s}>
                    <button
                      type="button"
                      onClick={() => ask(s)}
                      className="w-full rounded-sm border px-3 py-2 text-left text-sm transition-colors hover:bg-accent"
                    >
                      {s}
                    </button>
                  </li>
                ))}
              </ul>
            </div>
          ) : null}
          {entries.map((e, i) =>
            e.kind === 'user' ? (
              <p key={i} className="ml-auto max-w-[85%] rounded-lg bg-primary px-3 py-2 text-sm text-primary-foreground">
                {e.text}
              </p>
            ) : e.kind === 'analyst' ? (
              <div key={i} className="border-l-2 border-brand pl-4">
                <AnalystTurn entry={e} onAsk={ask} />
                {e.requestId ? <p className="mt-2 font-mono text-[10px] text-muted-foreground">Request {e.requestId}</p> : null}
              </div>
            ) : (
              <div key={i} role="alert" className="border-l-2 border-destructive pl-4 text-sm">
                <p className="font-medium text-destructive">{e.error}</p>
                {e.hint ? <p className="mt-1 text-xs text-muted-foreground">{e.hint}</p> : null}
              </div>
            ),
          )}
          {busy ? (
            <p className="flex items-center gap-2 text-sm text-muted-foreground">
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> Reading the ledger…
            </p>
          ) : null}
          <div ref={end} />
        </div>

        <form
          className="flex items-end gap-2 border-t px-4 py-3"
          onSubmit={(e) => {
            e.preventDefault();
            ask(draft);
          }}
        >
          <label htmlFor={`ask-${section}`} className="sr-only">
            Your question about {title}
          </label>
          <textarea
            id={`ask-${section}`}
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.shiftKey) {
                e.preventDefault();
                ask(draft);
              }
            }}
            rows={2}
            maxLength={1500}
            placeholder="Ask about this page's numbers…"
            className="min-h-[3rem] flex-1 resize-none rounded-md border bg-card px-3 py-2 text-sm placeholder:text-muted-foreground"
          />
          <Button type="submit" size="icon" disabled={busy || !draft.trim()} aria-label="Send question">
            <ArrowUp className="h-4 w-4" />
          </Button>
        </form>
      </SheetContent>
    </Sheet>
  );
}
