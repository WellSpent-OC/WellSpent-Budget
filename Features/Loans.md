# Loans and homes on the server

A loan is a debt Robin types in from his papers: a mortgage, a car loan, a pay later plan, a HELOC (home equity line of credit) or a credit card. A home is a place a person owns and lives in, with its values over time. Both are records the server stores for the group, beside budgets and bills. These scenarios are the server's side. The screens come later, behind the `debt` flag.

## LOAN-01 The server takes a loan, and a kind added later

Platforms: Server

- Given Robin and Leslie are in a group, and Leslie may add entries
- When Leslie's app sends a mortgage with a name, an amount and a rate
- Then the server stores it and sends back no refusal
- And it holds a kind the apps do not know yet, such as "studentLoan", the same way
- And it holds a loan with only a name and a kind, with no rate kept as no rate
- And a field this version of the server has never heard of comes back exactly as it was sent

## LOAN-02 Everyone in the group sees a loan

Platforms: Server

- Given Leslie has added a loan to a group
- When Robin, who joined with "from now on" history, syncs
- Then Robin receives the loan

## LOAN-03 Only its owner or a manager changes a loan

Platforms: Server

- Given Leslie added a loan
- When another member who may only add entries sends a change to it
- Then the server refuses with "only its owner or a manager can change it"
- And the loan stays as Leslie sent it
- When a manager of the group sends a change to it
- Then the server stores the change

## LOAN-04 A loan keeps the owner it was made with

Platforms: Server

- Given Leslie sends a new loan that names no owner
- Then the server stores it with Leslie as its owner
- When someone sends a loan that names a different person as its owner
- Then the server refuses with "a loan keeps the owner it was made with"

## LOAN-05 A loan stays in its own group, and unknown types are still refused

Platforms: Server

- Given Leslie is in a group
- When she sends a loan that names another group
- Then the server refuses with "the record does not match where it was sent"
- When she sends a record of a type no version of WellSpent has, even with a loan's body
- Then the server refuses with "unknown record type"

## LOAN-06 A home is stored the same way

Platforms: Server

- Given Leslie owns a home with a name and values over time
- When she sends it to the group
- Then the server stores it with her as its owner, and everyone in the group sees it
- And another member who may only add entries cannot change it, and the server says "only its owner or a manager can change it"
- And a home that names another group is refused with "the record does not match where it was sent"
- And the incomes and costs it lists are kept as sent, and the server does not check them against anything

## LOAN-07 A payment's link to its loan travels through the server

Platforms: Server

- Given a payment in a budget that names a loan by its ID
- When Leslie sends it and Robin syncs
- Then Robin receives the payment with the loan's ID in it, unchanged
- And an older payment with no loan ID is stored and returned as before
