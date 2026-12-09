import { findSection, type Section } from '@/lib/sections';
import type { SnowflakeQuery } from '@/lib/run-as';
import { GOLD } from '@/lib/constants';
import { shortError, type Row } from '@/lib/sv';

export const MAX_MESSAGES = 20;
export const MAX_TEXT = 1500;
export const MAX_ROWS = 500;

export type AnalystContent =
  | { type: 'text'; text: string }
  | { type: 'suggestions'; suggestions: string[] }
  | { type: 'sql'; statement: string; confidence?: unknown };

export type AnalystMessage = { role: 'user' | 'analyst'; content: AnalystContent[] };

export type SqlResult = {
  statement: string;
  columns: string[];
  rows: Row[];
  truncated: boolean;
  error?: string;
};

export type AnalystReply = {
  content: AnalystContent[];
  results: SqlResult[];
  requestId: string | null;
};

export class AnalystError extends Error {
  constructor(
    message: string,
    readonly status: number,
    readonly hint?: string,
  ) {
    super(message);
  }
}

/** Only a single read statement may run: Analyst answers with SELECT or WITH, nothing else is executed. */
export function isReadOnlySql(statement: string): boolean {
  const text = statement.trim().replace(/;\s*$/, '');
  if (!/^(select|with)\b/i.test(text)) return false;
  return !/;/.test(text);
}

/** Validate a client conversation and keep only the fields Cortex Analyst accepts. */
export function sanitizeMessages(input: unknown): AnalystMessage[] {
  if (!Array.isArray(input) || input.length === 0 || input.length > MAX_MESSAGES) {
    throw new AnalystError('Send between 1 and 20 messages.', 400);
  }
  const messages: AnalystMessage[] = input.map((raw) => {
    const m = raw as { role?: unknown; content?: unknown };
    if (m.role !== 'user' && m.role !== 'analyst') throw new AnalystError('Unknown message role.', 400);
    if (!Array.isArray(m.content)) throw new AnalystError('Message content is missing.', 400);
    const content: AnalystContent[] = [];
    for (const item of m.content as Record<string, unknown>[]) {
      if (item.type === 'text' && typeof item.text === 'string') {
        content.push({ type: 'text', text: item.text.slice(0, MAX_TEXT) });
      } else if (m.role === 'analyst' && item.type === 'sql' && typeof item.statement === 'string') {
        content.push({ type: 'sql', statement: item.statement.slice(0, 8000) });
      }
    }
    if (content.length === 0) throw new AnalystError('Message content is empty.', 400);
    return { role: m.role, content };
  });
  if (messages[messages.length - 1].role !== 'user') {
    throw new AnalystError('The last message must come from the user.', 400);
  }
  return messages;
}

/** Tell Analyst which branch the page is scoped to; row access policies stay the real filter. */
export function withScope(messages: AnalystMessage[], branch: number | null): AnalystMessage[] {
  if (branch === null) return messages;
  const last = messages[messages.length - 1];
  const content = last.content.map((c, i) =>
    c.type === 'text' && i === 0
      ? { type: 'text' as const, text: `${c.text}\n\nOnly consider BRANCH_ID = ${branch}.` }
      : c,
  );
  return [...messages.slice(0, -1), { ...last, content }];
}

export function describeFailure(status: number, body: string): AnalystError {
  const detail = body.replace(/\s+/g, ' ').slice(0, 300);
  console.error('[analyst] HTTP', status, detail);
  if (status === 401 || status === 403) {
    return new AnalystError(
      `Cortex Analyst refused this session (HTTP ${status}).`,
      502,
      `Check that the viewer role can read the semantic views, and that the app owner holds the caller grants in setup.sql, including GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER. Snowflake said: ${detail}`,
    );
  }
  if (status === 404) {
    return new AnalystError('A semantic view for this page was not found.', 502, detail);
  }
  return new AnalystError(`Cortex Analyst answered HTTP ${status}.`, 502, detail);
}

export async function callAnalyst(
  client: SnowflakeQuery,
  section: Section,
  messages: AnalystMessage[],
): Promise<{ content: AnalystContent[]; requestId: string | null }> {
  let response: Awaited<ReturnType<SnowflakeQuery['fetch']>>;
  try {
    response = await client.fetch('/api/v2/cortex/analyst/message', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        messages,
        semantic_models: section.views.map((v) => ({ semantic_view: `${GOLD}.${v}` })),
      }),
      timeoutMs: 120_000,
    });
  } catch (error) {
    console.error('[analyst] request failed', error);
    throw new AnalystError(
      'The app could not reach the Cortex Analyst endpoint.',
      502,
      `${shortError(error)}. If this is a network error, the service needs an external access integration for the account host.`,
    );
  }
  const requestId = response.headers.get('X-Snowflake-Request-Id');
  const text = await response.text();
  if (!response.ok) throw describeFailure(response.status, text);
  const body = JSON.parse(text) as { message?: { content?: AnalystContent[] } };
  return { content: body.message?.content ?? [], requestId };
}

/** Run each SQL block Analyst returned, on the same caller view, so policies apply to the viewer. */
export async function runSql(client: SnowflakeQuery, content: AnalystContent[]): Promise<SqlResult[]> {
  const results: SqlResult[] = [];
  for (const block of content) {
    if (block.type !== 'sql') continue;
    if (!isReadOnlySql(block.statement)) {
      results.push({
        statement: block.statement,
        columns: [],
        rows: [],
        truncated: false,
        error: 'Only a single SELECT or WITH statement can run here.',
      });
      continue;
    }
    try {
      const out = await client.query<Row>(block.statement.trim().replace(/;\s*$/, ''));
      results.push({
        statement: block.statement,
        columns: out.columns?.map((c: { name: string }) => c.name) ?? Object.keys(out.rows[0] ?? {}),
        rows: out.rows.slice(0, MAX_ROWS),
        truncated: out.rows.length > MAX_ROWS,
      });
    } catch (error) {
      console.error('[analyst] sql failed', error);
      results.push({
        statement: block.statement,
        columns: [],
        rows: [],
        truncated: false,
        error: shortError(error),
      });
    }
  }
  return results;
}

export async function ask(
  client: SnowflakeQuery,
  slug: string,
  rawMessages: unknown,
  branch: number | null,
): Promise<AnalystReply> {
  const section = findSection(slug);
  if (!section) throw new AnalystError('Unknown section.', 404);
  const messages = withScope(sanitizeMessages(rawMessages), branch);
  const { content, requestId } = await callAnalyst(client, section, messages);
  const results = await runSql(client, content);
  return { content, results, requestId };
}
