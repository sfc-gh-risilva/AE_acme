'use client';

import { Button } from '@/components/ui/button';
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table';
import { AGENTS, findAgent } from '@/lib/agents';
import type { AgentContent, AgentMessage } from '@/lib/agent';
import { cn } from '@/lib/utils';
import { ChatMarkdown } from '@/components/chat-markdown';
import { COWORK_URL } from '@/lib/constants';
import { ArrowUp, ExternalLink, Loader2, MessageCircle, X } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';

const STORAGE_KEY = 'acme-agent-chat';
const MIN_W = 320;
const MIN_H = 360;

type Entry =
  | { kind: 'user'; text: string }
  | { kind: 'agent'; content: AgentContent[] }
  | { kind: 'error'; error: string; hint?: string };

function toApi(entries: Entry[]): AgentMessage[] {
  const out: AgentMessage[] = [];
  for (const e of entries) {
    if (e.kind === 'user') out.push({ role: 'user', content: [{ type: 'text', text: e.text }] });
    if (e.kind === 'agent') {
      const text = e.content.filter((c) => c.type === 'text').map((c) => c.text).join('\n\n');
      if (text) out.push({ role: 'assistant', content: [{ type: 'text', text }] });
    }
  }
  return out;
}

const isNumber = (v: unknown) => v !== null && v !== '' && v !== undefined && Number.isFinite(Number(v));

function cellText(value: unknown): string {
  if (value === null || value === undefined) return '—';
  if (typeof value === 'boolean') return value ? 'Yes' : 'No';
  return String(value);
}

function AgentTable({ block }: { block: Extract<AgentContent, { type: 'table' }> }) {
  if (block.rows.length === 0) {
    return <p className="text-xs text-muted-foreground">No rows.</p>;
  }
  return (
    <div className="space-y-1">
      {block.title ? <p className="text-xs font-medium text-muted-foreground">{block.title}</p> : null}
      <div className="max-h-56 overflow-auto rounded-sm border">
        <Table className="text-xs">
          <TableHeader>
            <TableRow>
              {block.columns.map((c) => (
                <TableHead key={c} className="whitespace-nowrap py-1.5">
                  {c}
                </TableHead>
              ))}
            </TableRow>
          </TableHeader>
          <TableBody>
            {block.rows.map((r, i) => (
              <TableRow key={i}>
                {block.columns.map((c) => (
                  <TableCell key={c} numeric={isNumber(r[c])} className="whitespace-nowrap py-1">
                    {cellText(r[c])}
                  </TableCell>
                ))}
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>
    </div>
  );
}

function AgentTurn({ content }: { content: AgentContent[] }) {
  return (
    <div className="space-y-3">
      {content.map((block, i) =>
        block.type === 'text' ? (
          <ChatMarkdown key={i} text={block.text} />
        ) : (
          <AgentTable key={i} block={block} />
        ),
      )}
    </div>
  );
}

/**
 * Floating, global chat: lets the viewer pick one of the 8 department Cortex Agents and ask it
 * questions directly, independent of the page's own "Ask Cortex about <page>" sheet. Mounted once
 * in app/[section]/layout.tsx so it survives navigation; switching agents starts a fresh thread.
 */
export function AgentChat() {
  const [open, setOpen] = useState(false);
  const [agentId, setAgentId] = useState<string>('');
  const [entries, setEntries] = useState<Entry[]>([]);
  const [draft, setDraft] = useState('');
  const [busy, setBusy] = useState(false);
  const end = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ w: 420, h: 560 });
  const [restored, setRestored] = useState(false);

  useEffect(() => {
    try {
      const saved = JSON.parse(sessionStorage.getItem(STORAGE_KEY) ?? 'null');
      if (saved) {
        setOpen(Boolean(saved.open));
        setAgentId(saved.agentId ?? '');
        setEntries(Array.isArray(saved.entries) ? saved.entries : []);
        if (saved.size) setSize(saved.size);
      }
    } catch {}
    setRestored(true);
  }, []);

  useEffect(() => {
    if (!restored) return;
    try {
      sessionStorage.setItem(STORAGE_KEY, JSON.stringify({ open, agentId, entries, size }));
    } catch {}
  }, [restored, open, agentId, entries, size]);

  function startResize(e: React.PointerEvent, dx: 1 | 0, dy: 1 | 0) {
    e.preventDefault();
    const startX = e.clientX;
    const startY = e.clientY;
    const start = size;
    const maxW = window.innerWidth - 48;
    const maxH = window.innerHeight - 48;
    const move = (ev: PointerEvent) => {
      setSize({
        w: dx ? Math.min(maxW, Math.max(MIN_W, start.w + (startX - ev.clientX))) : start.w,
        h: dy ? Math.min(maxH, Math.max(MIN_H, start.h + (startY - ev.clientY))) : start.h,
      });
    };
    const up = () => {
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', up);
    };
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', up);
  }

  useEffect(() => {
    end.current?.scrollIntoView({ behavior: 'smooth', block: 'end' });
  }, [entries, busy]);

  function switchAgent(id: string) {
    setAgentId(id);
    setEntries([]);
    setDraft('');
  }

  async function ask(question: string) {
    const text = question.trim();
    if (!text || busy || !agentId) return;
    const next: Entry[] = [...entries, { kind: 'user', text }];
    setEntries(next);
    setDraft('');
    setBusy(true);
    try {
      const response = await fetch('/api/agent', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ agentId, messages: toApi(next).slice(-19) }),
      });
      const body = await response.json();
      if (!response.ok) {
        setEntries([...next, { kind: 'error', error: body.error ?? 'The question could not be answered.', hint: body.hint }]);
      } else {
        setEntries([...next, { kind: 'agent', content: body.content ?? [] }]);
      }
    } catch {
      setEntries([...next, { kind: 'error', error: 'The connection to the app was lost. Try again.' }]);
    } finally {
      setBusy(false);
    }
  }

  const info = agentId ? findAgent(agentId) : undefined;

  return (
    <div className="fixed bottom-6 right-6 z-50">
      {open ? (
        <div
          style={{ width: size.w, height: size.h, maxWidth: 'calc(100vw - 3rem)', maxHeight: 'calc(100vh - 3rem)' }}
          className="relative flex flex-col rounded-lg border bg-background shadow-xl"
        >
          <div
            onPointerDown={(e) => startResize(e, 0, 1)}
            className="absolute inset-x-3 -top-1 z-10 h-2 cursor-ns-resize touch-none"
            aria-hidden
          />
          <div
            onPointerDown={(e) => startResize(e, 1, 0)}
            className="absolute inset-y-3 -left-1 z-10 w-2 cursor-ew-resize touch-none"
            aria-hidden
          />
          <div
            onPointerDown={(e) => startResize(e, 1, 1)}
            className="absolute -left-1 -top-1 z-20 h-4 w-4 cursor-nwse-resize touch-none"
            aria-hidden
          />
          <div className="flex items-center justify-between gap-2 border-b px-4 py-3">
            <div className="min-w-0">
              <p className="text-sm font-medium">Ask an agent</p>
              <select
                value={agentId}
                onChange={(e) => switchAgent(e.target.value)}
                className="mt-1 w-full rounded-sm border bg-card px-2 py-1 text-xs"
              >
                <option value="" disabled>
                  Choose a department agent…
                </option>
                {AGENTS.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.label}
                  </option>
                ))}
              </select>
            </div>
            {(
              <a
                href={COWORK_URL}
                target="_blank"
                rel="noopener noreferrer"
                title="Sign in with your own Snowflake credentials"
                className="ml-auto flex shrink-0 items-center gap-1 rounded-sm px-2 py-1 text-xs text-muted-foreground hover:bg-accent hover:text-accent-foreground"
              >
                Open in Cowork <ExternalLink className="h-3 w-3" aria-hidden />
              </a>
            )}
            <button
              type="button"
              onClick={() => setOpen(false)}
              aria-label="Close chat"
              className="shrink-0 rounded-sm p-1 text-muted-foreground hover:bg-accent hover:text-accent-foreground"
            >
              <X className="h-4 w-4" />
            </button>
          </div>

          <div className="flex-1 space-y-4 overflow-y-auto px-4 py-3" aria-live="polite">
            {!agentId ? (
              <p className="text-sm text-muted-foreground">Pick a department above to start.</p>
            ) : entries.length === 0 ? (
              <p className="text-sm text-muted-foreground">{info?.blurb}. Ask it anything in plain language.</p>
            ) : null}
            {entries.map((e, i) =>
              e.kind === 'user' ? (
                <p key={i} className="ml-auto max-w-[85%] rounded-lg bg-primary px-3 py-2 text-sm text-primary-foreground">
                  {e.text}
                </p>
              ) : e.kind === 'agent' ? (
                <div key={i} className="border-l-2 border-brand pl-3">
                  <AgentTurn content={e.content} />
                </div>
              ) : (
                <div key={i} role="alert" className="border-l-2 border-destructive pl-3 text-sm">
                  <p className="font-medium text-destructive">{e.error}</p>
                  {e.hint ? <p className="mt-1 text-xs text-muted-foreground">{e.hint}</p> : null}
                </div>
              ),
            )}
            {busy ? (
              <p className="flex items-center gap-2 text-sm text-muted-foreground">
                <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> Thinking…
              </p>
            ) : null}
            <div ref={end} />
          </div>

          <form
            className="flex items-end gap-2 border-t px-3 py-2"
            onSubmit={(e) => {
              e.preventDefault();
              ask(draft);
            }}
          >
            <label htmlFor="agent-chat-input" className="sr-only">
              Your question
            </label>
            <textarea
              id="agent-chat-input"
              value={draft}
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && !e.shiftKey) {
                  e.preventDefault();
                  ask(draft);
                }
              }}
              rows={1}
              maxLength={1500}
              disabled={!agentId}
              placeholder={agentId ? 'Ask a question…' : 'Pick an agent first…'}
              className="min-h-[2.5rem] flex-1 resize-none rounded-md border bg-card px-3 py-2 text-sm placeholder:text-muted-foreground disabled:opacity-50"
            />
            <Button type="submit" size="icon" disabled={busy || !draft.trim() || !agentId} aria-label="Send question">
              <ArrowUp className="h-4 w-4" />
            </Button>
          </form>
        </div>
      ) : (
        <Button
          onClick={() => setOpen(true)}
          size="icon"
          className={cn('h-12 w-12 rounded-full shadow-lg')}
          aria-label="Open agent chat"
        >
          <MessageCircle className="h-5 w-5" />
        </Button>
      )}
    </div>
  );
}
