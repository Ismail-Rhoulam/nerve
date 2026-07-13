const accountTails = new Map<string, Promise<unknown>>();

/** Serializes every session-mutating operation for one LinkedIn account. */
export function withAccountMutex<T>(accountId: string, operation: () => Promise<T>): Promise<T> {
  const previous = accountTails.get(accountId) ?? Promise.resolve();
  const current = previous.catch(() => undefined).then(operation);
  accountTails.set(accountId, current);

  return current.finally(() => {
    if (accountTails.get(accountId) === current) accountTails.delete(accountId);
  });
}
