import { AGENTS, agentPath, findAgent } from '@/lib/agents';
import type { SnowflakeQuery } from '@/lib/run-as';
import { shortError } from '@/lib/sv';

export const MAX_MESSAGES = 20;
export const MAX_TEXT = 1500;
export const MAX_ROWS = 200;

export type AgentMessage = { role: 'user' | 'assistant'; content: { type: 'text'; text: string }[] };

export type AgentContent =
  | { type: 'text'; text: string }
  | { type: 'table'; title?: string; columns: string[]; rows: Record<string, unknown>[] };

export type AgentReply = { content: AgentContent[]; status: string | null };

export class AgentApiError extends Error {
  constructor(
    message: string,
    readonly status: number,
    readonly hint?: string,
  ) {
    super(message);
  }
}

/** Validate a client conversation: only plain text turns, alternating roles not enforced (agent tolerates repeats). */
export function sanitizeAgentMessages(input: unknown): AgentMessage[] {
  if (!Array.isArray(input) || input.length === 0 || input.length > MAX_MESSAGES) {
    throw new AgentApiError('Send between 1 and 20 messages.', 400);
  }
  const messages: AgentMessage[] = input.map((raw) => {
    const m = raw as { role?: unknown; content?: unknown };
    if (m.role !== 'user' && m.role !== 'assistant') throw new AgentApiError('Unknown message role.', 400);
    if (!Array.isArray(m.content)) throw new AgentApiError('Message content is missing.', 400);
    const content = (m.content as Record<string, unknown>[])
      .filter((item) => item.type === 'text' && typeof item.text === 'string')
      .map((item) => ({ type: 'text' as const, text: (item.text as string).slice(0, MAX_TEXT) }));
    if (content.length === 0) throw new AgentApiError('Message content is empty.', 400);
    return { role: m.role, content };
  });
  if (messages[messages.length - 1].role !== 'user') {
    throw new AgentApiError('The last message must come from the user.', 400);
  }
  return messages;
}

function describeFailure(status: number, body: string): AgentApiError {
  const detail = body.replace(/\s+/g, ' ').slice(0, 300);
  console.error('[agent] HTTP', status, detail);
  if (status === 401 || status === 403) {
    return new AgentApiError(
      `This agent refused the session (HTTP ${status}).`,
      502,
      `Check that the viewer's role holds USAGE on the agent (sql/08_agents_setup.sql section 2) and that the app owner holds GRANT INHERITED CALLER USAGE ON ALL AGENTS IN SCHEMA PROD_ACME.GOLD plus GRANT CALLER DATABASE ROLE SNOWFLAKE.CORTEX_USER (setup.sql). Snowflake said: ${detail}`,
    );
  }
  if (status === 404) {
    return new AgentApiError('That agent was not found or you cannot see it.', 502, detail);
  }
  return new AgentApiError(`The agent answered HTTP ${status}.`, 502, detail);
}

type ResultSet = {
  resultSetMetaData?: { rowType?: { name: string }[] };
  data?: unknown[][];
};

type RunApiContentItem =
  | { type: 'text'; text: string }
  | { type: 'table'; title?: string; result_set?: ResultSet }
  | { type: string; [key: string]: unknown };

function resultSetToTable(title: string | undefined, resultSet: ResultSet | undefined): AgentContent | null {
  const columns = resultSet?.resultSetMetaData?.rowType?.map((c) => c.name) ?? [];
  const data = resultSet?.data ?? [];
  if (columns.length === 0) return null;
  const rows = data.slice(0, MAX_ROWS).map((r) => Object.fromEntries(columns.map((c, i) => [c, r[i]])));
  return { type: 'table', title, columns, rows };
}

/** Keep only what the widget renders: text and tables. Tool calls, charts and maps are dropped for v1. */
function toAgentContent(items: RunApiContentItem[]): AgentContent[] {
  const out: AgentContent[] = [];
  for (const item of items) {
    if (item.type === 'text' && typeof (item as { text?: unknown }).text === 'string') {
      out.push({ type: 'text', text: (item as { text: string }).text });
    } else if (item.type === 'table') {
      const table = resultSetToTable(
        (item as { title?: string }).title,
        (item as { result_set?: ResultSet }).result_set,
      );
      if (table) out.push(table);
    }
  }
  return out;
}

export async function callAgent(
  client: SnowflakeQuery,
  agentId: string,
  messages: AgentMessage[],
): Promise<AgentReply> {
  const info = findAgent(agentId);
  if (!info) throw new AgentApiError('Unknown agent.', 404, `Known agents: ${AGENTS.map((a) => a.id).join(', ')}`);
  const { database, schema, name } = agentPath(info.id);

  let response: Awaited<ReturnType<SnowflakeQuery['fetch']>>;
  try {
    response = await client.fetch(`/api/v2/databases/${database}/schemas/${schema}/agents/${name}:run`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ messages, stream: false }),
      timeoutMs: 120_000,
    });
  } catch (error) {
    console.error('[agent] request failed', error);
    throw new AgentApiError(
      'The app could not reach this agent.',
      502,
      `${shortError(error)}. If this is a network error, the service needs an external access integration for the account host.`,
    );
  }
  const text = await response.text();
  if (!response.ok) throw describeFailure(response.status, text);
  const body = JSON.parse(text) as { content?: RunApiContentItem[]; status?: string };
  return { content: toAgentContent(body.content ?? []), status: body.status ?? null };
}
