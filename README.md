# svproteam-infra
Setup scripts for the SVProTeam automation server (Contabo).
Each change to `RUN_SCRIPT` runs that script from `scripts/` on the server through GitHub Actions; the run log is the record of what was done.
Secrets (set in GitHub, never committed): `DEPLOY_SSH_KEY`, `SERVER_HOST`.
