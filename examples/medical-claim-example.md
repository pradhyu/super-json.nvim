# Medical Claims Example

Press `<leader>jM` (or `:SuperJson md_live`) to open the live side-by-side JSON preview.

```test
---
claimType: "Professional"
sourceSystem: "LegacyClaims"
schema:
  type: object
  required: ["claims"]
  properties:
    claims:
      type: array
      items:
        type: object
        required: ["claimId", "patient", "diagnosisCodes", "amount"]
        properties:
          claimId: { type: "string" }
          amount: { type: "number", minimum: 0 }
---

# Claims

| claimId | patient.id | patient.name | diagnosisCodes[] | diagnosisCodes[] | amount |
|---------|------------|--------------|------------------|------------------|--------|
| CL-7788 | P-99       | Alice Smith  | I10              | E11.9            | 150.00 |
| CL-9922 | P-44       | Bob Jones    | M54.5            |                  | 75.50  |
```
