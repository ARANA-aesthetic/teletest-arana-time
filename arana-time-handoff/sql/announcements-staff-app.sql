-- สำเนาจาก ERP supabase/migrations/20261220000488_announcements_staff_app.sql (ประกาศในแอปสตาฟ) · รันที่ ERP ครั้งเดียว
-- ประกาศถึงพนักงาน → แอป ARANA Staff ด้วย (ออม 20/12/2569)
--   หน้า ERP "ตั้งค่า › ประกาศถึงพนักงาน" (00461) เลือกได้ว่าแสดงที่ ERP / แอปสตาฟ และเลือกตำแหน่งในแอปสตาฟ (ว่าง = ทุกตำแหน่ง)
--   แอปสตาฟ: ประกาศที่ยังไม่รับทราบ = ตัวแดง + แถบบนหน้าแรกตอนเปิดแอป → เปิดอ่าน → กด "รับทราบ" (ไม่ต้องเซ็น)
--   HR/เจ้าของ/ผู้จัดการ ดูรายชื่อคนรับทราบในแอปสตาฟได้ในหน้าเดิม
--   แอปสตาฟเรียกผ่าน RPC ที่ตรวจ token พนักงาน (private.portal_check) เท่านั้น
alter table public.announcements add column if not exists apps text[] not null default '{erp}';
alter table public.announcements add column if not exists staff_positions text[] not null default '{}';
alter table public.announcements add column if not exists manual_url text;

create table if not exists public.announcement_staff_acks (
  announcement_id uuid not null references public.announcements(id) on delete cascade,
  at_employee_id text not null,
  name text,
  job_title text,
  branch text,
  acked_at timestamptz not null default now(),
  primary key (announcement_id, at_employee_id)
);
alter table public.announcement_staff_acks enable row level security;
drop policy if exists asa_read on public.announcement_staff_acks;
create policy asa_read on public.announcement_staff_acks for select to authenticated
  using (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'hr') or public.has_role(auth.uid(), 'manager'));
grant select on public.announcement_staff_acks to authenticated;

-- ประกาศนี้ถึงพนักงานคนนี้ไหม (แอปสตาฟ)
create or replace function private.ann_for_staff(a public.announcements, p_job text, p_branch text)
returns boolean language sql stable set search_path to '' as $$
  select a.cancelled_at is null
     and (a.expires_at is null or a.expires_at > now())
     and 'staff' = any(coalesce(a.apps, '{erp}'))
     and (coalesce(array_length(a.staff_positions, 1), 0) = 0 or btrim(coalesce(p_job, '')) = any(a.staff_positions))
     and (coalesce(array_length(a.branches, 1), 0) = 0 or coalesce(p_branch, '') = 'Back Office' or btrim(coalesce(p_branch, '')) = any(a.branches));
$$;

create or replace function public.portal_announcements(p_token text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'SESSION_EXPIRED'); end if;
  return jsonb_build_object('ok', true, 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id', a.id, 'category', a.category, 'title', a.title, 'what_new', a.what_new, 'where_see', a.where_see,
             'todo', a.todo, 'body', a.body, 'require_ack', a.require_ack, 'manual_url', a.manual_url, 'created_at', a.created_at,
             'created_by_name', a.created_by_name,
             'acked_at', (select k.acked_at from public.announcement_staff_acks k where k.announcement_id = a.id and k.at_employee_id = v->>'at_employee_id'))
           order by a.created_at desc)
      from public.announcements a
     where private.ann_for_staff(a, v->>'job_title', v->>'branch')
       and a.created_at > now() - interval '90 days'), '[]'::jsonb));
end $$;

create or replace function public.portal_announcement_ack(p_token text, p_id uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v jsonb; a public.announcements;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'SESSION_EXPIRED'); end if;
  select * into a from public.announcements where id = p_id;
  if not found or not private.ann_for_staff(a, v->>'job_title', v->>'branch') then return jsonb_build_object('ok', false, 'error', 'NOT_FOUND'); end if;
  insert into public.announcement_staff_acks (announcement_id, at_employee_id, name, job_title, branch)
    values (p_id, v->>'at_employee_id', coalesce(nullif(v->>'nickname', ''), v->>'name'), v->>'job_title', v->>'branch')
    on conflict do nothing;
  return jsonb_build_object('ok', true);
end $$;

revoke all on function private.ann_for_staff(public.announcements, text, text) from public, anon, authenticated;
revoke all on function public.portal_announcements(text) from public;
revoke all on function public.portal_announcement_ack(text, uuid) from public;
grant execute on function public.portal_announcements(text) to anon, authenticated;
grant execute on function public.portal_announcement_ack(text, uuid) to anon, authenticated;

-- ข้อความ Telegram: ประกาศที่ส่งเข้าแอปสตาฟ บอกให้เปิดแอป ARANA Staff (แก้เฉพาะประโยคนี้)
do $mig$
declare d text; n text;
begin
  d := pg_get_functiondef('private.announcement_telegram()'::regprocedure);
  n := replace(d, $q$E'\n\nกรุณาเปิด ERP แล้วกด "รับทราบ"'$q$,
    $q$E'\n\nกรุณาเปิด ' || case when 'staff' = any(coalesce(new.apps, '{erp}')) and 'erp' = any(coalesce(new.apps, '{erp}')) then 'ERP หรือแอป ARANA Staff'
                                when 'staff' = any(coalesce(new.apps, '{erp}')) then 'แอป ARANA Staff' else 'ERP' end || ' แล้วกด "รับทราบ"'$q$);
  if n = d then raise exception 'ไม่พบประโยค "กรุณาเปิด ERP แล้วกด รับทราบ"'; end if;
  execute n;
end $mig$;
