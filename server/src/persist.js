// Runtime persistence lives in postgresRepository.js and memoryRepository.js.
// schema.sql is applied separately. This module intentionally performs no DDL.
export function assertNoRuntimeDdl(source) {
  return !/\b(CREATE|ALTER|DROP)\s+(TABLE|ROLE|INDEX)\b/i.test(source);
}
