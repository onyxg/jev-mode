# Agent instructions

## Commit authorship and privacy

This repository is public. Commit metadata must not expose a real name,
employer, or work or personal email address.

- Author and commit only as `onyxg <12340537+onyxg@users.noreply.github.com>`.
- Before committing, verify the repository-local identity, which overrides any
  global identity:

  ```sh
  git config --local user.name onyxg
  git config --local user.email 12340537+onyxg@users.noreply.github.com
  git config --local commit.gpgsign false
  ```

- Do not sign commits or tags: the available signing key identifies a real
  name. Do not override `commit.gpgsign` for this repository.
- Do not add `Signed-off-by` or `Co-authored-by` trailers for people. The
  Copilot no-reply trailer is acceptable.
- Before pushing, check the author and committer of every new commit:

  ```sh
  git log origin/main..HEAD --format='%an <%ae> | %cn <%ce>'
  ```

  If any commit shows a different identity, rewrite it before pushing.

## Content privacy

Do not commit employer names, internal links, internal documentation
references, real names, email addresses, home-directory paths, credentials,
or private hostnames. Use clearly fake values in tests and examples.
