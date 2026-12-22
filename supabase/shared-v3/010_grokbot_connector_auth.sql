-- Check the same revocable credential before MCP initialization and discovery.
create function private.grokbot_connector_authorized(p_token text) returns boolean
language sql stable security definer set search_path='' as $$
  select private.require_grokbot_connector(p_token) is not null;
$$;

create function public.grokbot_connector_authorized(p_token text) returns boolean
language sql stable security invoker set search_path='' as $$
  select private.grokbot_connector_authorized(p_token);
$$;

revoke all on function private.grokbot_connector_authorized(text),
  public.grokbot_connector_authorized(text) from public, anon, authenticated;
grant execute on function private.grokbot_connector_authorized(text),
  public.grokbot_connector_authorized(text) to anon;
