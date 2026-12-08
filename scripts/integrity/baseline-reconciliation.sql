-- Read-only. Inconsistencies that already existed when the ledger baseline was taken (counts only).
-- The baseline proves nothing changed AFTER it; it does not prove history before it was correct.
BEGIN READ ONLY;
SELECT 'approved expenses without a balance deduction record' AS check, count(*) FROM expenses e
 WHERE e.status = 'approved' AND NOT EXISTS (SELECT 1 FROM expense_balance_deductions d WHERE d.expense_id = e.id)
UNION ALL SELECT 'not-approved expenses that have a deduction record', count(*) FROM expenses e
 WHERE e.status <> 'approved' AND EXISTS (SELECT 1 FROM expense_balance_deductions d WHERE d.expense_id = e.id)
UNION ALL SELECT 'deduction amount differs from approved expense amount', count(*) FROM expenses e
  JOIN expense_balance_deductions d ON d.expense_id = e.id WHERE e.status = 'approved' AND d.expense_amount <> e.total_amount
UNION ALL SELECT 'balance ledger rows whose arithmetic is wrong', count(*) FROM balance_ledger WHERE balance_after <> balance_before + amount_delta
UNION ALL SELECT 'deduction rows whose arithmetic is wrong', count(*) FROM expense_balance_deductions WHERE balance_after <> balance_before - expense_amount
UNION ALL SELECT 'deduction rows pointing at a missing expense', count(*) FROM expense_balance_deductions d WHERE NOT EXISTS (SELECT 1 FROM expenses e WHERE e.id = d.expense_id)
UNION ALL SELECT 'reversal ledger rows pointing at a missing entry', count(*) FROM balance_ledger b WHERE b.reversal_of IS NOT NULL AND NOT EXISTS (SELECT 1 FROM balance_ledger x WHERE x.id = b.reversal_of)
UNION ALL SELECT 'live receipt attachments with no stored object', count(*) FROM attachments a
 WHERE a.deleted_at IS NULL AND NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'receipts'
   AND o.name = COALESCE(NULLIF(a.storage_path, ''), regexp_replace(regexp_replace(a.file_url, '\?.*$', ''), '^.*/receipts/', '')));
ROLLBACK;
