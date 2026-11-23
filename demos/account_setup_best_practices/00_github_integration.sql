/*=============================================================================
  00 - GitHub integration with Snowflake (Git repository object)

  Purpose
    Connect a GitHub repository to Snowflake so SQL scripts, notebooks and
    procedures can be read (FETCH) and executed directly from Git:
      EXECUTE IMMEDIATE FROM @GOVERNANCE.INTEGRATIONS.REPO_AE_ACME/branches/main/<file>.sql;

  Objects created
    | Object                                   | Type             | Level   |
    |------------------------------------------|------------------|---------|
    | GOVERNANCE.INTEGRATIONS                  | Schema (managed) | Schema  |
    | GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO    | Secret (PAT)     | Schema  |
    | API_GITHUB_SFC_GH_RISILVA                | API integration  | Account |
    | GOVERNANCE.INTEGRATIONS.REPO_AE_ACME     | Git repository   | Schema  |

  Design decisions (best practices)
    - ACCOUNTADMIN creates the API integration (CREATE INTEGRATION is an
      account-level privilege) and the dependent objects. No additional
      privileges are granted to system roles.
    - API_ALLOWED_PREFIXES is limited to the GitHub owner, not all of github.com.
    - ALLOWED_AUTHENTICATION_SECRETS lists only the approved secret (not ALL).
    - The shared secret is READ-ONLY. Pushing from Workspaces should use a
      personal secret per user (USER$<user> database), never a shared one.
    - Use a GitHub fine-grained PAT scoped to the single repository, with an
      expiration date:
        Repository access : Only select repositories -> AE_acme
        Permissions       : Contents = Read-only, Metadata = Read-only
    - Never commit this file with a real token. Replace the placeholder only
      in the session where you run it.

  Prerequisite: notebook 01 (database GOVERNANCE exists, owner SYSADMIN).
=============================================================================*/

/*-----------------------------------------------------------------------------
  Step 1 - Schema for integration objects (owner SYSADMIN, managed access)
-----------------------------------------------------------------------------*/
USE ROLE SYSADMIN;

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.INTEGRATIONS
    WITH MANAGED ACCESS
    COMMENT = 'Secrets and Git repository objects for external integrations. Managed access. Owner: SYSADMIN';

/*-----------------------------------------------------------------------------
  Step 2 - Secret with the GitHub PAT (read-only)
  ACCOUNTADMIN inherits SYSADMIN, so it can create objects in the schema
  without extra grants.
-----------------------------------------------------------------------------*/
USE ROLE ACCOUNTADMIN;

CREATE SECRET IF NOT EXISTS GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO
    TYPE = PASSWORD
    USERNAME = 'sfc-gh-risilva'
    PASSWORD = '<GITHUB_FINE_GRAINED_PAT>'   -- REPLACE at run time, do not commit
    COMMENT = 'GitHub fine-grained PAT, read-only, repo AE_acme. Rotate before expiration';

/*-----------------------------------------------------------------------------
  Step 3 - API integration (account level)
-----------------------------------------------------------------------------*/
CREATE API INTEGRATION IF NOT EXISTS API_GITHUB_SFC_GH_RISILVA
    API_PROVIDER = GIT_HTTPS_API
    API_ALLOWED_PREFIXES = ('https://github.com/sfc-gh-risilva')
    ALLOWED_AUTHENTICATION_SECRETS = (GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO)
    ENABLED = TRUE
    COMMENT = 'Git HTTPS integration restricted to github.com/sfc-gh-risilva';

/*-----------------------------------------------------------------------------
  Step 4 - Git repository object
-----------------------------------------------------------------------------*/
CREATE GIT REPOSITORY IF NOT EXISTS GOVERNANCE.INTEGRATIONS.REPO_AE_ACME
    API_INTEGRATION = API_GITHUB_SFC_GH_RISILVA
    GIT_CREDENTIALS = GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO
    ORIGIN = 'https://github.com/sfc-gh-risilva/AE_acme.git'
    COMMENT = 'ACME demo repository (read-only clone)';

/*-----------------------------------------------------------------------------
  Step 5 - Verify
-----------------------------------------------------------------------------*/
ALTER GIT REPOSITORY GOVERNANCE.INTEGRATIONS.REPO_AE_ACME FETCH;

SHOW GIT BRANCHES IN GIT REPOSITORY GOVERNANCE.INTEGRATIONS.REPO_AE_ACME;

LS @GOVERNANCE.INTEGRATIONS.REPO_AE_ACME/branches/main/;

/*-----------------------------------------------------------------------------
  Usage examples
-----------------------------------------------------------------------------*/
-- Refresh from GitHub before running scripts (or schedule it with a task)
-- ALTER GIT REPOSITORY GOVERNANCE.INTEGRATIONS.REPO_AE_ACME FETCH;

-- Run a SQL script straight from the repository
-- EXECUTE IMMEDIATE FROM @GOVERNANCE.INTEGRATIONS.REPO_AE_ACME/branches/main/<path>/<file>.sql;

-- Delegate read access to a functional role (never to a system role).
-- In a managed-access schema the schema owner (SYSADMIN) issues schema grants;
-- the integration grant is issued by its owner (ACCOUNTADMIN).
-- USE ROLE SYSADMIN;
-- GRANT USAGE ON DATABASE GOVERNANCE TO ROLE FR_PLATFORM_ENGINEER;
-- GRANT USAGE ON SCHEMA GOVERNANCE.INTEGRATIONS TO ROLE FR_PLATFORM_ENGINEER;
-- GRANT READ ON GIT REPOSITORY GOVERNANCE.INTEGRATIONS.REPO_AE_ACME TO ROLE FR_PLATFORM_ENGINEER;

/*-----------------------------------------------------------------------------
  Token rotation (before the PAT expires)
-----------------------------------------------------------------------------*/
-- ALTER SECRET GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO SET PASSWORD = '<NEW_GITHUB_PAT>';

/*-----------------------------------------------------------------------------
  Rollback
-----------------------------------------------------------------------------*/
-- DROP GIT REPOSITORY IF EXISTS GOVERNANCE.INTEGRATIONS.REPO_AE_ACME;
-- DROP API INTEGRATION IF EXISTS API_GITHUB_SFC_GH_RISILVA;
-- DROP SECRET IF EXISTS GOVERNANCE.INTEGRATIONS.SEC_GITHUB_RO;
