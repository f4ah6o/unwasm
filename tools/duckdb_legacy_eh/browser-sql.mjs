export async function checkBaseQueries(conn) {
  async function rows(sql, project) {
    return (await conn.query(sql)).toArray().map(project);
  }
  function equal(label, actual, expected) {
    const encode = x => JSON.stringify(x, (_key, v) => typeof v === 'bigint' ? v + 'n' : v);
    if (encode(actual) !== encode(expected)) {
      throw new Error(label + ': ' + encode(actual) + ' != ' + encode(expected));
    }
  }
  equal('scalar', await rows('SELECT 42::INTEGER AS answer', r => r.answer), [42]);
  equal('group with NULL', await rows(
    'SELECT k, sum(v)::BIGINT AS n FROM (VALUES (1,8),(1,NULL),(1,34),(2,NULL)) t(k,v) GROUP BY k ORDER BY k',
    r => [r.k,r.n]), [[1,42n],[2,null]]);
  try {
    await conn.query('SELECT * FROM missing_table');
    throw new Error('catalog error was not returned');
  } catch (e) {
    if (!/Catalog Error[\s\S]*missing_table/i.test(String(e))) throw e;
  }
  equal('post-error BIGINT', await rows(
    'SELECT 9007199254740993::BIGINT AS n', r => r.n), [9007199254740993n]);
  return ['scalar', 'group with NULL', 'catalog error', 'post-error BIGINT'];
}
