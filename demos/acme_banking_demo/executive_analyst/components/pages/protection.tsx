import { DataTable } from '@/components/data-table';
import { Block, Empty, Notice, StatStrip } from '@/components/ledger';
import { ProjectionTest } from '@/components/projection-test';
import { count } from '@/lib/fmt';
import type { loadProtection } from '@/lib/loaders';

type Data = Awaited<ReturnType<typeof loadProtection>>;

const MASKED = '***MASKED***';

/** One fictional customer through the three tiers of the masking policies. */
const SAMPLE = [
  ['Name', 'QUASI_ID', 'María Gómez', 'M***', MASKED],
  ['Email', 'QUASI_ID', 'maria.gomez@mail.example.com', 'm***@mail.example.com', MASKED],
  ['Phone', 'QUASI_ID', '+57 3001234567', '***4567', MASKED],
  ['Birth date', 'SENSITIVE', '1984-03-12', '1984-01-01', 'NULL'],
  ['Annual income', 'SENSITIVE', '48,250', '50,000', 'NULL'],
  ['Postal code', 'SENSITIVE', '110111', '***111', MASKED],
  ['National ID', 'IDENTIFIER', '1020304050', '******4050', MASKED],
  ['City', 'GEO', 'Bogotá', 'Bogotá', 'Bogotá'],
].map(([column, category, full, partial, none]) => ({ column, category, full, partial, none }));

const ROLES = [
  { family: 'Risk and compliance, data engineering', allows: 'Full values, and the only roles that can select national IDs and card numbers' },
  { family: 'Branch managers, country directors, CFO and finance, sales managers', allows: 'Partial values, and only the rows of their own branches or country' },
  { family: 'Marketing analysts, app consumers', allows: 'Masked values; customer tables must be joined on the key, never listed' },
  { family: 'Junior service agents', allows: 'Masked values, and only groups of at least 10 customers' },
];

export function ProtectionPage({ data, role }: { data: Data; role: string }) {
  return (
    <>
      <p className="max-w-prose text-sm leading-relaxed">
        Customer data in this bank is protected by <strong>tags and policies</strong>, not by code in the app. A tag on a
        column says what the data is; the policy attached to that tag decides what each role may see. Every panel below
        runs as you, so the result is what your role is allowed to read.
      </p>

      {data.refsReadable ? (
        <StatStrip
          stats={[
            { label: 'Columns masked by policy', value: count(data.maskedColumns) },
            { label: 'Policy types on this table', value: count(data.policyKinds) },
          ]}
        />
      ) : null}

      <Block title="What this session reads" note={`Eight customers from DIM_CUSTOMER, queried as role ${role}. The query has no masking logic; the policies rewrite the values on the way out.`} delay={60}>
        {data.sampleError ? (
          <Notice tone="warn">This panel could not load: {data.sampleError}</Notice>
        ) : data.sample.length === 0 ? (
          <Empty>No customers visible for this scope.</Empty>
        ) : (
          <DataTable
            caption="Customer personal data as this role sees it, after masking"
            rows={data.sample}
            columns={[
              { key: 'CUSTOMER_ID', label: 'Customer' },
              { key: 'DISPLAY_NAME', label: 'Name' },
              { key: 'EMAIL', label: 'Email' },
              { key: 'PHONE', label: 'Phone' },
              { key: 'BIRTH_DATE', label: 'Birth date', kind: 'date' },
              { key: 'ANNUAL_INCOME', label: 'Annual income' },
              { key: 'POSTAL_CODE', label: 'Postal code' },
              { key: 'CITY', label: 'City' },
            ]}
          />
        )}
      </Block>

      <Block title="The same customer through three roles" note="A fictional customer run through the rules of the masking policies: the full role sees the value, the partial role a reduced form, everyone else a mask or nothing." delay={100}>
        <DataTable
          caption="One fictional customer as the full, partial and no-access roles would see it"
          rows={SAMPLE}
          columns={[
            { key: 'column', label: 'Column' },
            { key: 'category', label: 'Category' },
            { key: 'full', label: 'Full access' },
            { key: 'partial', label: 'Partial access' },
            { key: 'none', label: 'No PII role' },
          ]}
        />
      </Block>

      <div className="space-y-6">
        <Block title="Policies attached to DIM_CUSTOMER" note="Policies are attached to tags, so a new column with the tag is protected at once." delay={140}>
          {data.catalog.length === 0 ? (
            <Empty>The policy catalog is not readable from this app.</Empty>
          ) : (
            <DataTable
              caption="Governance policies attached to the customer dimension, with their tags"
              rows={data.catalog}
              columns={[
                { key: 'kind', label: 'Policy type' },
                { key: 'policy', label: 'Policy' },
                { key: 'tag', label: 'Driven by tag' },
                { key: 'columns', label: 'Applies to' },
              ]}
            />
          )}
        </Block>
        <Block title="Blocked outright: projection policy" note="National ID and passport number cannot be selected at all, not even masked, except by risk and data engineering roles." delay={180}>
          <ProjectionTest />
        </Block>
      </div>

      <Block title="Roles and what they receive" delay={220}>
        <DataTable
          caption="How each role family is treated by the data protection policies"
          rows={ROLES}
          columns={[
            { key: 'family', label: 'Role family' },
            { key: 'allows', label: 'What the policies allow' },
          ]}
        />
      </Block>
    </>
  );
}
