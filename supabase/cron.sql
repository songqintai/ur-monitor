-- 用 Supabase pg_cron 每小时准时触发 GitHub Actions 的抓取工作流（workflow_dispatch）
--
-- 为什么需要：GitHub 自带的 schedule 触发器在平台繁忙时会被延后/丢弃，
-- 实测设置每小时一次，平均却要 6.6 小时才跑一次。workflow_dispatch 是 API 调用，基本秒级启动。
--
-- 准备：在 GitHub 建一个 Fine-grained personal access token
--   https://github.com/settings/personal-access-tokens/new
--   - Repository access: Only select repositories → ur-monitor
--   - Permissions → Repository permissions → Actions: Read and write（其他都不用给）
--   - Expiration: 按需设置，到期后要换新 token（重新执行第 2 步即可）
--
-- 用法：把下面第 2 步里的 <YOUR_GITHUB_TOKEN> 换成上面的 token，
--       在 Supabase 控制台 SQL Editor 里整个执行一次。重复执行也没问题（会覆盖成最新的 token 和计划）。
--       执行后不要把填了 token 的这份 SQL 保存进仓库。

-- 1. 开启扩展（也可以在控制台 Database → Extensions 里打开）
create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 2. 把 GitHub token 存进 Vault（加密保存，不会以明文出现在 cron 任务定义里）
do $$
declare
  token text := '<YOUR_GITHUB_TOKEN>';
  existing uuid;
begin
  select id into existing from vault.secrets where name = 'github_actions_token';
  if existing is null then
    perform vault.create_secret(token, 'github_actions_token', 'ur-monitor: 触发 fetch-data.yml 用');
  else
    perform vault.update_secret(existing, token);
  end if;
end $$;

-- 3. 每小时整点（UTC，和 JST 只差整数小时，不影响）调用 workflow_dispatch
--    同名任务再次 schedule 会直接覆盖
select cron.schedule(
  'trigger-ur-fetch',
  '0 * * * *',
  $$
  select net.http_post(
    url     := 'https://api.github.com/repos/songqintai/ur-monitor/actions/workflows/fetch-data.yml/dispatches',
    headers := jsonb_build_object(
      'Accept', 'application/vnd.github+json',
      'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'github_actions_token'),
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent', 'ur-monitor-pg-cron'
    ),
    body    := '{"ref": "main"}'::jsonb,
    timeout_milliseconds := 10000
  );
  $$
);

-- ===== 确认用（单独执行）=====

-- 立即手动触发一次，测试 token 是否可用（然后去 GitHub Actions 页面看有没有新的运行）
-- select net.http_post(
--   url := 'https://api.github.com/repos/songqintai/ur-monitor/actions/workflows/fetch-data.yml/dispatches',
--   headers := jsonb_build_object('Accept','application/vnd.github+json','X-GitHub-Api-Version','2022-11-28','User-Agent','ur-monitor-pg-cron',
--     'Authorization','Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'github_actions_token')),
--   body := '{"ref": "main"}'::jsonb);

-- GitHub 的返回结果：status_code = 204 表示成功；401 = token 错误/过期；404 = token 没有这个仓库的 Actions 权限
-- select id, status_code, content, created from net._http_response order by created desc limit 10;

-- cron 任务本身的执行记录
-- select start_time, status, return_message from cron.job_run_details order by start_time desc limit 10;

-- 停止定时触发
-- select cron.unschedule('trigger-ur-fetch');
