import { Block, Notice, StatStrip } from '@/components/ledger';
import { count } from '@/lib/fmt';
import type { loadAccess } from '@/lib/loaders';

type Data = Awaited<ReturnType<typeof loadAccess>>;
type Side = Data['owner'];

function Column({ title, code, side }: { title: string; code: string; side: Side }) {
  return (
    <div>
      <h3 className="text-xl">{title}</h3>
      <p className="mb-5 mt-1 font-mono text-xs text-muted-foreground">{code}</p>
      {side.error ? (
        <Notice tone="warn">This side could not be read: {side.error}</Notice>
      ) : (
        <>
          <StatStrip
            stats={[
              { label: 'Branches in DIM_BRANCH', value: count(side.tableBranches) },
              { label: 'Branches in the semantic view', value: count(side.viewBranches) },
            ]}
          />
          <p className="mt-4 text-sm text-muted-foreground">
            User <code className="font-mono text-foreground">{side.user}</code> · role{' '}
            <code className="font-mono text-foreground">{side.role}</code>
          </p>
        </>
      )}
    </div>
  );
}

export function AccessPage({ data }: { data: Data }) {
  return (
    <>
      <p className="max-w-prose text-sm leading-relaxed">
        The same two queries, run twice in this one app. The only difference is whose privileges the query carries.
      </p>
      <Block title="Owner's rights against your rights" delay={40}>
        <div className="grid gap-6 md:grid-cols-2">
          <Column title="Owner's rights" code="snowflake.query(sql)" side={data.owner} />
          <Column title="Your rights" code="(await asCaller()).query(sql)" side={data.viewer} />
        </div>
      </Block>
      <Notice>
        The owner side is unfiltered because the app owner does not hold FR_BRANCH_MANAGER, so the branch policy lets it
        through. The semantic view shows the same split as the table: it reads the same policy-protected data, so every
        number in this app, and every answer from Cortex Analyst, is already scoped to you.
      </Notice>
    </>
  );
}
