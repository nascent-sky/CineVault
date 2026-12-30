# Run as an authorized project owner. Never accept a client-provided role.
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)]
  [guid]$UserId,
  [ValidateSet('Status', 'Grant', 'Revoke')]
  [string]$Action = 'Status'
)

$ErrorActionPreference = 'Stop'
$project = 'ubipqawlbwkotlmagdox'
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
  if ((Get-Content -LiteralPath 'supabase/.temp/project-ref' -Raw).Trim() -ne $project) {
    throw 'Link the CineVault project before managing moderators.'
  }
  # Parse the UUID before interpolation. No email, username or user metadata
  # can select the account or supply additional SQL.
  $id = $UserId.ToString('D')
  $eligible = "id = '$id' and email_confirmed_at is not null and deleted_at is null and (banned_until is null or banned_until <= now())"
  if ($Action -ne 'Status') {
    if (!$PSCmdlet.ShouldProcess("CineVault user $id", "$Action moderator access")) { return }
    $query = if ($Action -eq 'Grant') {
      "insert into cinevault_private.moderators (user_id) select id from auth.users where $eligible on conflict (user_id) do nothing"
    } else {
      "delete from cinevault_private.moderators where user_id = '$id'"
    }
    npx --no-install supabase db query --remote --yes $query | Out-Null
    if ($LASTEXITCODE) { throw 'Moderator update failed.' }
  }
  $query = "select exists(select from auth.users where $eligible) as eligible, exists(select from cinevault_private.moderators where user_id = '$id') as moderator"
  $result = npx --no-install supabase db query --remote --read-only $query | ConvertFrom-Json
  if ($LASTEXITCODE -or $result.rows.Count -ne 1) { throw 'Could not verify the assignment.' }
  $row = $result.rows[0]
  if ($Action -eq 'Grant' -and !$row.moderator) {
    throw 'No grant was made. Check the Auth UUID and confirm the active account email first.'
  }
  if ($Action -eq 'Revoke' -and $row.moderator) { throw 'Revocation was not confirmed.' }
  $row
} finally {
  Pop-Location
}
