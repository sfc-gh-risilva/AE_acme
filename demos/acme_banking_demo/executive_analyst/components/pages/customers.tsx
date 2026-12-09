import { DataTable } from '@/components/data-table';
import { Block, Empty, Notice, PanelErrors, StatStrip } from '@/components/ledger';
import { count, usd } from '@/lib/fmt';
import type { loadCustomers } from '@/lib/loaders';

type Data = Awaited<ReturnType<typeof loadCustomers>>;

export function CustomersPage({
  data,
  customer,
  hrefForCustomer,
}: {
  data: Data;
  customer: string | null;
  hrefForCustomer: (id: string) => string;
}) {
  const picked = customer ? data.customers.find((c) => String(c.CUSTOMER_ID) === customer) : null;
  const open = data.tickets.filter((t) => t.IS_OPEN === true || t.IS_OPEN === 'true').length;

  return (
    <>
      <PanelErrors errors={data.errors} />
      <Block title="Top customers by deposits" note="The 200 largest. Personal data is masked by policy, so what you read depends on your role.">
        {data.customers.length === 0 ? (
          <Empty>No customers visible for this scope.</Empty>
        ) : (
          <DataTable
            caption="Top customers by deposits for the selected scope"
            rows={data.customers}
            columns={[
              { key: 'CUSTOMER_ID', label: 'Customer', href: (r) => hrefForCustomer(String(r.CUSTOMER_ID)) },
              { key: 'DISPLAY_NAME', label: 'Name' },
              { key: 'SEGMENT', label: 'Segment' },
              { key: 'CUSTOMER_STATUS', label: 'Status' },
              { key: 'CREDIT_BAND', label: 'Credit band' },
              { key: 'DEPOSITS_USD', label: 'Deposits', kind: 'number', format: usd },
              { key: 'LOANS_OUTSTANDING_USD', label: 'Loans', kind: 'number', format: usd },
              { key: 'PRODUCTS_HELD', label: 'Products', kind: 'number', format: count },
              { key: 'LAST_TRANSACTION_DATE', label: 'Last transaction', kind: 'date' },
              { key: 'IS_CHURNED', label: 'Churned', kind: 'bool' },
            ]}
          />
        )}
      </Block>

      <Block
        title={customer ? `Recent transactions of ${picked ? String(picked.DISPLAY_NAME) : customer}` : 'Recent transactions'}
        note={customer ? `Customer ${customer}. Source: FCT_TRANSACTIONS` : 'Choose a customer ID in the table above to see their latest activity.'}
        delay={60}
      >
        {!customer ? null : data.transactions.length === 0 ? (
          <Empty>No transactions for this customer.</Empty>
        ) : (
          <DataTable
            caption="Recent transactions for the selected customer"
            rows={data.transactions}
            columns={[
              { key: 'TRANSACTION_TS', label: 'When', kind: 'datetime' },
              { key: 'DIRECTION', label: 'Direction' },
              { key: 'CATEGORY', label: 'Category' },
              { key: 'CHANNEL', label: 'Channel' },
              { key: 'CURRENCY', label: 'Currency' },
              { key: 'AMOUNT_USD', label: 'Amount (USD)', kind: 'number', format: usd },
              { key: 'PRODUCT_FAMILY', label: 'Product family' },
            ]}
          />
        )}
      </Block>

      <Block title="Latest support tickets" note="The 100 most recent. Source: FCT_SUPPORT_TICKETS" delay={100}>
        {data.tickets.length === 0 ? (
          <Empty>No support tickets visible for this scope.</Empty>
        ) : (
          <div className="space-y-5">
            <StatStrip
              stats={[
                { label: 'Tickets shown', value: count(data.tickets.length) },
                { label: 'Still open', value: count(open) },
              ]}
            />
            <DataTable
              caption="Latest support tickets for the selected scope"
              rows={data.tickets}
              columns={[
                { key: 'TICKET_ID', label: 'Ticket' },
                { key: 'OPENED_TS', label: 'Opened', kind: 'datetime' },
                { key: 'CHANNEL', label: 'Channel' },
                { key: 'PRIORITY', label: 'Priority' },
                { key: 'SUBJECT', label: 'Subject' },
                { key: 'SEGMENT', label: 'Segment' },
                { key: 'IS_OPEN', label: 'Open', kind: 'bool' },
                { key: 'SLA_MET', label: 'SLA met', kind: 'bool' },
              ]}
            />
          </div>
        )}
      </Block>
      <Notice>Ask Cortex Analyst for totals across all customers in scope; the table above is a sample of the largest.</Notice>
    </>
  );
}
