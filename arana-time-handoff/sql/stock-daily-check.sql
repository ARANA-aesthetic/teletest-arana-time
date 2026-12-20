-- สำเนาจาก ERP supabase/migrations/20261220000483_stock_daily_check.sql (ใช้ร่วมกับหน้า เช็กสต็อก ในแอปสตาฟ) · รันที่ ERP ครั้งเดียว
-- เช็กสต็อกประจำวัน (ออม 20/12/2569)
--   ผู้ช่วยแพทย์ เช็กทุกเช้าในแอปสตาฟ: ยอดมาจากระบบ (แก้ไม่ได้) · กด "ตรง" หรือ "ไม่ตรง" + นับได้จริง + เหตุผล + รูป
--   ส่งผลเช็ก "ไม่เปลี่ยนยอดสต็อก" · ส่วนต่างไปให้บัญชี/เจ้าของตรวจในหน้า ERP "ตรวจสต็อกประจำวัน"
--   บัญชีปรับยอดด้วยหน้า "ปรับปรุงสต็อก" เดิม (มีบันทึกคนปรับ + เหตุผล) แล้วกด "ปรับแล้ว" / "ไม่ปรับ"
--   หน้าแรกแอปสตาฟ: ทรีตเมนต์ / Beauty Consult / ผู้จัดการ / เจ้าของ / บัญชี เห็นสต็อกวันนี้ (ขายได้ / ใกล้หมด / หมด)
--   11:30 น. สาขาที่ยังไม่ส่ง → แจ้งเตือน Telegram (บอท ERP เดิม · ห้องสาขา + ห้องรวม)
--   ทุกรายการต้องถ่ายรูปจากกล้องตอนเช็ก (ห้ามเลือกรูปเก่า) · บันทึกเวลาที่ถ่ายให้บัญชีดู (ออม 20/12/2569)
--   ตรวจสต็อกประจำเดือน (kind='audit'): ผู้จัดการเขต เดือนละ 2 ครั้ง · บัญชี เดือนละ 1 ครั้ง · พี่เจนหรือพี่ออม เดือนละ 1 ครั้ง
--     ใช้หน้าเดียวกันในแอปสตาฟ (เลือกสาขาได้) · ERP แสดงว่าเดือนนี้ใครครบ/ยังไม่ครบ · วันที่ 25 ขึ้นไปเตือนในห้องรวม
--   แยกหมวด (ออม 20/12/2569): med = ยา/หัตถการ → ผู้ช่วยแพทย์ทุกเช้า · treatment = วิตามิน/ของทรีตเมนต์ → ทรีตเมนต์ทุกเช้า
--     supplies = ของใช้ในร้าน (สเปรย์ น้ำยาล้าง ความสะอาด) → เช็กลิสต์เดือนละครั้งต่อสาขา (ผู้ช่วยแพทย์/ทรีตเมนต์/BC คนใดก็ได้)
--   รูปเก็บที่ storage "stock-check-photos" (ย่อรูปก่อนส่ง) · เวลาถ่ายที่บัญชีเห็น = เวลารูปขึ้นระบบ
--   แอปสตาฟเรียกผ่าน RPC ที่ตรวจ token พนักงาน (private.portal_check) เท่านั้น · ไม่มีการเขียนตาราง stock_items

-- รายการที่ต้องเช็ก (บัญชีเพิ่ม/ลบได้ในหน้า ERP)
create table if not exists public.stock_daily_track (
  stock_item_id uuid primary key references public.stock_items(id) on delete cascade,
  check_group text not null default 'med' check (check_group in ('med', 'treatment', 'supplies')),
  added_by text,
  created_at timestamptz not null default now()
);

create table if not exists public.stock_daily_checks (
  id bigserial primary key,
  check_date date not null,
  branch text not null,
  submitted_at timestamptz not null default now(),
  submitted_by text,
  at_employee_id text,
  erp_employee_id uuid,
  item_count int not null default 0,
  mismatch_count int not null default 0,
  kind text not null default 'daily' check (kind in ('daily', 'audit', 'monthly')),
  check_group text not null default 'med' check (check_group in ('med', 'treatment', 'supplies', 'all')),
  audit_group text check (audit_group in ('manager', 'accounting', 'exec'))
);
-- เช็กประจำวัน 1 ครั้ง/สาขา/วัน · ตรวจประจำเดือนทำได้หลายครั้ง
create unique index if not exists stock_daily_checks_daily_once on public.stock_daily_checks (check_date, branch, check_group) where kind = 'daily';
create index if not exists stock_daily_checks_audit_idx on public.stock_daily_checks (check_date) where kind = 'audit';

create table if not exists public.stock_daily_check_lines (
  id bigserial primary key,
  check_id bigint not null references public.stock_daily_checks(id) on delete cascade,
  stock_item_id uuid not null,
  item_name text,
  unit text,
  system_qty numeric not null default 0,
  ok boolean not null,
  counted_qty numeric,
  reason text,
  photo_file_id text,
  photo_taken_at timestamptz,
  review_status text not null default 'none' check (review_status in ('none', 'pending', 'adjusted', 'dismissed')),
  reviewed_by text,
  reviewed_at timestamptz,
  review_note text
);
create index if not exists stock_daily_check_lines_check_idx on public.stock_daily_check_lines (check_id);
create index if not exists stock_daily_check_lines_pending_idx on public.stock_daily_check_lines (review_status) where review_status = 'pending';

alter table public.stock_daily_track enable row level security;
alter table public.stock_daily_checks enable row level security;
alter table public.stock_daily_check_lines enable row level security;

-- ERP: อ่านได้ทุกคนในคลินิก · แก้รายการเช็ก/ผลตรวจ = บัญชี (finance) / เจ้าของ / ผู้จัดการ
drop policy if exists sdt_read on public.stock_daily_track;
create policy sdt_read on public.stock_daily_track for select to authenticated using (public.is_clinic_staff(auth.uid()));
drop policy if exists sdt_write on public.stock_daily_track;
create policy sdt_write on public.stock_daily_track for all to authenticated
  using (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance') or public.has_role(auth.uid(), 'manager'))
  with check (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance') or public.has_role(auth.uid(), 'manager'));
drop policy if exists sdc_read on public.stock_daily_checks;
create policy sdc_read on public.stock_daily_checks for select to authenticated using (public.is_clinic_staff(auth.uid()));
drop policy if exists sdl_read on public.stock_daily_check_lines;
create policy sdl_read on public.stock_daily_check_lines for select to authenticated using (public.is_clinic_staff(auth.uid()));
grant select on public.stock_daily_track, public.stock_daily_checks, public.stock_daily_check_lines to authenticated;
grant insert, update, delete on public.stock_daily_track to authenticated;

-- ตั้งต้นรายการเช็ก: BOTOX / filler / ยกกระชับ / แฟต / ฉีดหน้าใส + Mounjaro (ตามโพสต์เช็กสต็อกของผู้ช่วยแพทย์)
insert into public.stock_daily_track (stock_item_id, check_group, added_by)
select id, 'med', 'ตั้งต้น (00483)' from public.stock_items
 where coalesce(is_active, true)
   and (category in ('BOTOX', 'filler', 'ยกกระชับ', 'แฟต', 'ฉีดหน้าใส', 'ดริปวิตามิน') or name ilike '%mounjaro%')
on conflict do nothing;
insert into public.stock_daily_track (stock_item_id, check_group, added_by)
select id, 'treatment', 'ตั้งต้น (00483)' from public.stock_items
 where coalesce(is_active, true) and category in ('วิตามิน MN (ยา)', 'วิตามิน Mn (อุปกรณ์)', 'ทรีทเม้นท์', 'อุปกรณ์ทรีทเม้นท์')
on conflict do nothing;
insert into public.stock_daily_track (stock_item_id, check_group, added_by)
select id, 'supplies', 'ตั้งต้น (00483)' from public.stock_items
 where coalesce(is_active, true)
   and (category = 'วัสดุอุปกรณ์ทั่วไป'
        or (category in ('อุปกรณ์', 'อื่นๆ') and (name ilike '%น้ำยา%' or name ilike '%สเปรย์%' or name ilike '%ดับกลิ่น%'
            or name ilike '%ทิชชู%' or name ilike '%แอลกอฮอล์%' or name ilike '%ถุงขยะ%' or name ilike '%สบู่%')))
on conflict do nothing;

-- ที่เก็บรูปเช็กสต็อก (ไม่เปิดสาธารณะ) · แอปสตาฟอัปโหลดได้เฉพาะโฟลเดอร์ "วันนี้" (YYYY-MM-DD/สาขา/ไฟล์) · อ่าน/ลบไม่ได้
-- ERP ผู้ใช้ในคลินิกเปิดดูได้ (หน้า ตรวจสต็อกประจำวัน)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('stock-check-photos', 'stock-check-photos', false, 5242880, array['image/*'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists scp_anon_insert on storage.objects;
create policy scp_anon_insert on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'stock-check-photos'
    and (storage.foldername(name))[1] = to_char((now() at time zone 'Asia/Bangkok')::date, 'YYYY-MM-DD'));
drop policy if exists scp_read on storage.objects;
create policy scp_read on storage.objects for select to authenticated
  using (bucket_id = 'stock-check-photos' and public.is_clinic_staff((select auth.uid())));

-- ใครทำอะไรได้ (ตามตำแหน่งในทะเบียนพนักงาน)
create or replace function private.stock_daily_role(p_job text)
returns text language sql immutable set search_path to '' as $$
  select case
    when btrim(coalesce(p_job, '')) in ('ผู้ช่วยแพทย์', 'ทรีทเม้นท์') then 'submit'
    when btrim(coalesce(p_job, '')) in ('ผู้จัดการเขต', 'หัวหน้าฝ่ายปฏิบัติการ', 'กรรมการบริษัท', 'ที่ปรึกษาธุรกิจ', 'บัญชี', 'การเงินและบัญชี') then 'all'
    when btrim(coalesce(p_job, '')) in ('Beauty Consult', 'พี่เลี้ยง') then 'view'
    else 'none' end;
$$;
-- หมวดที่ส่งได้: ผู้ช่วยแพทย์ = ยา (ทุกวัน) · ทรีตเมนต์ = วิตามินทรีตเมนต์ (ทุกวัน) · ของใช้ในร้าน (เดือนละครั้ง) = ผู้ช่วยแพทย์/ทรีตเมนต์/BC
create or replace function private.stock_daily_groups(p_job text)
returns text[] language sql immutable set search_path to '' as $$
  select case btrim(coalesce(p_job, ''))
    when 'ผู้ช่วยแพทย์' then array['med', 'supplies']
    when 'ทรีทเม้นท์' then array['treatment', 'supplies']
    when 'Beauty Consult' then array['supplies']
    else array[]::text[] end;
$$;

-- กลุ่มตรวจประจำเดือน (ตามตำแหน่ง)
create or replace function private.stock_audit_group(p_job text)
returns text language sql immutable set search_path to '' as $$
  select case
    when btrim(coalesce(p_job, '')) = 'ผู้จัดการเขต' then 'manager'
    when btrim(coalesce(p_job, '')) = 'บัญชี' then 'accounting'
    when btrim(coalesce(p_job, '')) in ('การเงินและบัญชี', 'หัวหน้าฝ่ายปฏิบัติการ', 'กรรมการบริษัท') then 'exec'
    else null end;
$$;

-- รายการวันนี้ของสาขา (ยอดจากระบบ)
create or replace function private.stock_daily_items(p_branch text, p_group text)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', i.id, 'name', i.name, 'unit', i.unit,
      'qty', coalesce(nullif(i.qty_by_branch ->> p_branch, '')::numeric, 0),
      'min_qty', coalesce(i.min_qty, 0)
    ) order by i.category, i.name), '[]'::jsonb)
  from public.stock_daily_track t join public.stock_items i on i.id = t.stock_item_id
  where coalesce(i.is_active, true) and (p_group = 'all' or t.check_group = p_group);
$$;
-- หน้าเช็กสต็อกในแอปสตาฟ: p_group = med / treatment / supplies / all (ตรวจประจำเดือน) · ไม่ส่ง = หมวดแรกที่ส่งได้
create or replace function public.portal_stock_daily(p_token text, p_branch text default null, p_group text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; r text; br text; today date := (now() at time zone 'Asia/Bangkok')::date; c record; lines jsonb; branches jsonb;
        grps text[]; grp text; agrp text; status jsonb;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', coalesce(v->>'error', 'SESSION_EXPIRED')); end if;
  r := private.stock_daily_role(v->>'job_title');
  if r = 'none' then return jsonb_build_object('ok', true, 'role', 'none'); end if;
  grps := private.stock_daily_groups(v->>'job_title');
  agrp := private.stock_audit_group(v->>'job_title');
  br := nullif(btrim(coalesce(v->>'branch', '')), '');
  if r = 'all' and nullif(btrim(coalesce(p_branch, '')), '') is not null then br := btrim(p_branch); end if;
  select coalesce(jsonb_agg(b.name order by b.name), '[]'::jsonb) into branches from arana_time.branches b where b.name <> 'Back Office';
  if br is null or br = 'Back Office' then
    return jsonb_build_object('ok', true, 'role', r, 'branch', null, 'branches', branches, 'date', today, 'groups', to_jsonb(grps), 'audit_group', agrp);
  end if;
  grp := coalesce(nullif(p_group, ''), case when r = 'all' then 'all' else coalesce(grps[1], 'med') end);
  if grp not in ('med', 'treatment', 'supplies', 'all') then grp := 'med'; end if;
  -- ผลที่ส่งแล้ว: ยา/ทรีตเมนต์ = วันนี้ · ของใช้ในร้าน = เดือนนี้
  if grp <> 'all' then
    select * into c from public.stock_daily_checks x
     where x.branch = br and x.check_group = grp and x.kind <> 'audit'
       and (case when grp = 'supplies' then date_trunc('month', x.check_date) = date_trunc('month', today) else x.check_date = today end)
     order by x.submitted_at desc limit 1;
    if found then
      select coalesce(jsonb_agg(jsonb_build_object('stock_item_id', l.stock_item_id, 'ok', l.ok, 'system_qty', l.system_qty,
        'counted_qty', l.counted_qty, 'reason', l.reason, 'review_status', l.review_status, 'photo_taken_at', l.photo_taken_at) order by l.id), '[]'::jsonb)
        into lines from public.stock_daily_check_lines l where l.check_id = c.id;
    end if;
  end if;
  -- สถานะวันนี้ของสาขา (หน้าแรก)
  select jsonb_build_object(
    'med', (select to_char(x.submitted_at at time zone 'Asia/Bangkok', 'HH24:MI') from public.stock_daily_checks x where x.branch = br and x.check_group = 'med' and x.kind = 'daily' and x.check_date = today),
    'treatment', (select to_char(x.submitted_at at time zone 'Asia/Bangkok', 'HH24:MI') from public.stock_daily_checks x where x.branch = br and x.check_group = 'treatment' and x.kind = 'daily' and x.check_date = today),
    'supplies', (select max(x.check_date) from public.stock_daily_checks x where x.branch = br and x.check_group = 'supplies' and x.kind = 'monthly' and date_trunc('month', x.check_date) = date_trunc('month', today)),
    'pending', (select count(*) from public.stock_daily_check_lines l join public.stock_daily_checks x on x.id = l.check_id where x.branch = br and l.review_status = 'pending')
  ) into status;
  return jsonb_build_object('ok', true, 'role', r, 'branch', br, 'branches', branches, 'date', today, 'deadline', '11:30',
    'groups', to_jsonb(grps), 'group', grp, 'status', status,
    'audit_group', agrp,
    'audit_done_month', (select count(*) from public.stock_daily_checks a where a.kind = 'audit'
       and a.audit_group = agrp and date_trunc('month', a.check_date) = date_trunc('month', today)
       and (agrp <> 'manager' or a.at_employee_id = v->>'at_employee_id')),
    'items', private.stock_daily_items(br, case when grp = 'all' then 'all' else grp end),
    'check', case when c.id is null then null else jsonb_build_object('submitted_at', c.submitted_at, 'by', c.submitted_by,
      'mismatch_count', c.mismatch_count, 'lines', lines) end);
end $$;

-- ส่งผลเช็ก: p_kind = daily (ยา/ทรีตเมนต์) · monthly (ของใช้ในร้าน) · audit (ตรวจประจำเดือน ผู้จัดการ/บัญชี/พี่เจนหรือพี่ออม)
-- ยอดระบบอ่านจากฐานข้อมูลตอนส่ง (ไม่เชื่อค่าจากเครื่อง) · ไม่แตะยอดสต็อก · ทุกรายการที่มีของต้องมีรูปที่ถ่ายวันนี้
create or replace function public.portal_stock_daily_submit(p_token text, p_lines jsonb, p_kind text default 'daily', p_branch text default null, p_group text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v jsonb; br text; today date := (now() at time zone 'Asia/Bangkok')::date; cid bigint; l jsonb; it record; grp text; agrp text;
        n int := 0; mm int := 0; okv boolean; cnt numeric; why text; msg text := ''; pid text; pat timestamptz; grps text[]; title text; k int;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'SESSION_EXPIRED'); end if;
  grps := private.stock_daily_groups(v->>'job_title');
  if p_kind = 'audit' then
    agrp := private.stock_audit_group(v->>'job_title');
    if agrp is null then return jsonb_build_object('ok', false, 'error', 'NOT_ALLOWED'); end if;
    grp := coalesce(nullif(p_group, ''), 'all');
    br := nullif(btrim(coalesce(p_branch, '')), '');
    if br is null or not exists (select 1 from arana_time.branches b where b.name = br and b.name <> 'Back Office') then
      return jsonb_build_object('ok', false, 'error', 'NO_BRANCH');
    end if;
  elsif p_kind in ('daily', 'monthly') then
    grp := coalesce(nullif(p_group, ''), case when p_kind = 'monthly' then 'supplies' else grps[1] end);
    if grp is null or not (grp = any(grps)) or (p_kind = 'monthly') <> (grp = 'supplies') then
      return jsonb_build_object('ok', false, 'error', 'NOT_ALLOWED');
    end if;
    br := nullif(btrim(coalesce(v->>'branch', '')), '');
    if br is null or br = 'Back Office' then return jsonb_build_object('ok', false, 'error', 'NO_BRANCH'); end if;
    if exists (select 1 from public.stock_daily_checks x where x.branch = br and x.check_group = grp and x.kind = p_kind
               and (case when p_kind = 'monthly' then date_trunc('month', x.check_date) = date_trunc('month', today) else x.check_date = today end)) then
      return jsonb_build_object('ok', false, 'error', 'ALREADY_SUBMITTED');
    end if;
  else
    return jsonb_build_object('ok', false, 'error', 'BAD_KIND');
  end if;
  if grp not in ('med', 'treatment', 'supplies', 'all') then return jsonb_build_object('ok', false, 'error', 'BAD_GROUP'); end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then return jsonb_build_object('ok', false, 'error', 'EMPTY'); end if;
  insert into public.stock_daily_checks (check_date, branch, submitted_by, at_employee_id, erp_employee_id, kind, audit_group, check_group)
    values (today, br, coalesce(nullif(v->>'nickname', ''), v->>'name'), v->>'at_employee_id', nullif(v->>'erp_employee_id', '')::uuid, p_kind, agrp, grp)
    returning id into cid;
  for l in select * from jsonb_array_elements(p_lines) loop
    select i.id, i.name, i.unit, coalesce(nullif(i.qty_by_branch ->> br, '')::numeric, 0) qty into it
      from public.stock_daily_track t join public.stock_items i on i.id = t.stock_item_id
     where i.id = nullif(l->>'stock_item_id', '')::uuid and (grp = 'all' or t.check_group = grp);
    if not found then continue; end if;
    okv := coalesce((l->>'ok')::boolean, false);
    cnt := case when okv then null else nullif(l->>'counted_qty', '')::numeric end;
    why := nullif(btrim(coalesce(l->>'reason', '')), '');
    if not okv and (cnt is null or why is null) then
      raise exception 'รายการ % ไม่ตรง ต้องใส่จำนวนที่นับได้และเหตุผล', it.name;
    end if;
    -- รูปต้องอยู่ในที่เก็บ stock-check-photos โฟลเดอร์วันนี้ · เวลาถ่าย = เวลาที่รูปขึ้นระบบ (เวลาเซิร์ฟเวอร์ แก้จากเครื่องไม่ได้)
    pid := left(nullif(btrim(coalesce(l->>'photo_file_id', '')), ''), 300);
    pat := null;
    if pid is not null then
      select o.created_at into pat from storage.objects o
       where o.bucket_id = 'stock-check-photos' and o.name = pid and split_part(o.name, '/', 1) = to_char(today, 'YYYY-MM-DD');
    end if;
    if (it.qty > 0 or not okv) and pat is null then
      raise exception 'รายการ % ต้องถ่ายรูปแนบ (ถ่ายจากกล้องวันนี้)', it.name;
    end if;
    insert into public.stock_daily_check_lines (check_id, stock_item_id, item_name, unit, system_qty, ok, counted_qty, reason, photo_file_id, photo_taken_at, review_status)
      values (cid, it.id, it.name, it.unit, it.qty, okv, cnt, left(why, 300), pid, pat, case when okv then 'none' else 'pending' end);
    n := n + 1;
    if not okv then
      mm := mm + 1;
      msg := msg || E'\n* ' || coalesce(it.name, '') || ' ระบบ ' || trim(to_char(it.qty, 'FM999G999G990D##'))
        || ' นับได้ ' || trim(to_char(cnt, 'FM999G999G990D##')) || coalesce(' ' || it.unit, '') || ' (' || why || ')';
    end if;
  end loop;
  if n = 0 then raise exception 'ไม่มีรายการที่ต้องเช็ก'; end if;
  -- ต้องเช็กครบทุกรายการที่ระบบมีของ (กันเช็กแค่บางตัว)
  select count(*) into k from public.stock_daily_track t join public.stock_items i on i.id = t.stock_item_id
   where coalesce(i.is_active, true) and (grp = 'all' or t.check_group = grp)
     and coalesce(nullif(i.qty_by_branch ->> br, '')::numeric, 0) > 0
     and not exists (select 1 from public.stock_daily_check_lines x where x.check_id = cid and x.stock_item_id = i.id);
  if k > 0 then raise exception 'ยังเช็กไม่ครบ เหลืออีก % รายการ', k; end if;
  update public.stock_daily_checks set item_count = n, mismatch_count = mm where id = cid;
  if mm > 0 then
    title := case when p_kind = 'audit' then 'ตรวจสต็อกประจำเดือน' when grp = 'supplies' then 'เช็กของใช้ในร้าน'
                  when grp = 'treatment' then 'เช็กสต็อกทรีตเมนต์' else 'เช็กสต็อกยา' end;
    perform private.stock_alert_send(br, title || ' | ARANA CLINIC สาขา' || br || E'\n'
      || 'ไม่ตรง ' || mm || ' รายการ (รอบัญชีตรวจ) · โดย ' || coalesce(nullif(v->>'nickname', ''), v->>'name', '-') || msg);
  end if;
  return jsonb_build_object('ok', true, 'items', n, 'mismatch', mm);
end $$;

-- ERP: บัญชี/เจ้าของ/ผู้จัดการ บันทึกผลตรวจส่วนต่าง (ปรับยอดจริงทำที่หน้า "ปรับปรุงสต็อก" เดิม)
create or replace function public.stock_daily_review(p_line_id bigint, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path to '' as $$
declare who text;
begin
  if not (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance') or public.has_role(auth.uid(), 'manager')) then
    raise exception 'ไม่มีสิทธิ์ตรวจสต็อก';
  end if;
  if p_status not in ('adjusted', 'dismissed', 'pending') then raise exception 'สถานะไม่ถูกต้อง'; end if;
  select coalesce(nullif(p.full_name, ''), u.email) into who from auth.users u left join public.profiles p on p.id = u.id where u.id = auth.uid();
  update public.stock_daily_check_lines
     set review_status = p_status, review_note = left(nullif(btrim(coalesce(p_note, '')), ''), 300),
         reviewed_by = case when p_status = 'pending' then null else who end,
         reviewed_at = case when p_status = 'pending' then null else now() end
   where id = p_line_id and ok = false;
  if not found then raise exception 'ไม่พบรายการ'; end if;
end $$;

-- 11:30 น. เตือน: ยา/ทรีตเมนต์ที่ยังไม่ส่งวันนี้ · ตั้งแต่วันที่ 25: ของใช้ในร้าน + ตรวจประจำเดือนที่ยังไม่ครบ
create or replace function private.stock_daily_remind()
returns int language plpgsql security definer set search_path to '' as $$
declare b record; g record; cnt int := 0; today date := (now() at time zone 'Asia/Bangkok')::date; miss text := ''; chat text;
        lag text := ''; e record; k int; br_msg text;
begin
  for b in select a.name from arana_time.branches a where a.name <> 'Back Office' order by a.name loop
    br_msg := '';
    for g in select * from (values ('med', 'สต็อกยา (ผู้ช่วยแพทย์)'), ('treatment', 'สต็อกทรีตเมนต์ (ทรีตเมนต์)')) t(grp, label) loop
      if exists (select 1 from public.stock_daily_track t join public.stock_items i on i.id = t.stock_item_id
                  where t.check_group = g.grp and coalesce(i.is_active, true))
         and not exists (select 1 from public.stock_daily_checks c where c.check_date = today and c.branch = b.name and c.kind = 'daily' and c.check_group = g.grp) then
        br_msg := br_msg || E'\n* ' || g.label;
      end if;
    end loop;
    if extract(day from today) >= 25
       and exists (select 1 from public.stock_daily_track t where t.check_group = 'supplies')
       and not exists (select 1 from public.stock_daily_checks c where c.branch = b.name and c.kind = 'monthly' and c.check_group = 'supplies'
                       and date_trunc('month', c.check_date) = date_trunc('month', today)) then
      br_msg := br_msg || E'\n* ของใช้ในร้าน (เช็กเดือนละครั้ง)';
    end if;
    if br_msg <> '' then
      perform private.stock_alert_send(b.name, 'เตือน 11:30 น. | ARANA CLINIC สาขา' || b.name || E'\n' || 'ยังไม่ส่งเช็กสต็อกในแอปสตาฟ:' || br_msg);
      miss := miss || E'\n\nสาขา' || b.name || br_msg;
      cnt := cnt + 1;
    end if;
  end loop;
  -- ตรวจประจำเดือน: ผู้จัดการเขต คนละ 2 ครั้ง · บัญชี 1 ครั้ง · พี่เจนหรือพี่ออม 1 ครั้ง
  if extract(day from today) >= 25 then
    for e in select a.id, coalesce(nullif(a.nickname, ''), a.name) nm from arana_time.employees a
              where coalesce(a.active, true) and private.stock_audit_group(a.job_title) = 'manager' loop
      select count(*) into k from public.stock_daily_checks c where c.kind = 'audit' and c.at_employee_id = e.id and date_trunc('month', c.check_date) = date_trunc('month', today);
      if k < 2 then lag := lag || E'\n* ผู้จัดการ ' || e.nm || ' ตรวจแล้ว ' || k || '/2'; end if;
    end loop;
    if not exists (select 1 from public.stock_daily_checks c where c.kind = 'audit' and c.audit_group = 'accounting' and date_trunc('month', c.check_date) = date_trunc('month', today)) then
      lag := lag || E'\n* บัญชี ยังไม่ได้ตรวจเดือนนี้'; end if;
    if not exists (select 1 from public.stock_daily_checks c where c.kind = 'audit' and c.audit_group = 'exec' and date_trunc('month', c.check_date) = date_trunc('month', today)) then
      lag := lag || E'\n* พี่เจน / พี่ออม ยังไม่ได้ตรวจเดือนนี้'; end if;
    if lag <> '' then miss := miss || E'\n\nตรวจสต็อกประจำเดือนยังไม่ครบ' || lag; cnt := cnt + 1; end if;
  end if;
  if cnt > 0 then
    select nullif(btrim(coalesce(s.telegram_chat_default, '')), '') into chat from public.notify_settings s where s.id = 1 and s.telegram_enabled;
    if chat is not null then
      begin perform private.telegram_send(chat, 'เช็กสต็อก 11:30 น.' || miss);
      exception when others then null; end;
    end if;
  end if;
  return cnt;
end $$;

revoke all on function private.stock_daily_role(text) from public, anon, authenticated;
revoke all on function private.stock_daily_items(text, text) from public, anon, authenticated;
revoke all on function private.stock_daily_groups(text) from public, anon, authenticated;
revoke all on function private.stock_audit_group(text) from public, anon, authenticated;
revoke all on function private.stock_daily_remind() from public, anon, authenticated;
revoke all on function public.portal_stock_daily(text, text, text) from public;
revoke all on function public.portal_stock_daily_submit(text, jsonb, text, text, text) from public;
grant execute on function public.portal_stock_daily(text, text, text) to anon, authenticated;
grant execute on function public.portal_stock_daily_submit(text, jsonb, text, text, text) to anon, authenticated;
revoke all on function public.stock_daily_review(bigint, text, text) from public, anon;
grant execute on function public.stock_daily_review(bigint, text, text) to authenticated;

-- สิทธิ์หน้า ERP "ตรวจสต็อกประจำวัน" (stk-daily): เหมือนหน้า "ปรับปรุงสต็อก"
insert into public.role_permissions (role, page_key, can_view, can_edit, can_delete)
select role, 'stk-daily', can_view, can_edit, false from public.role_permissions p
 where p.page_key = 'stk-adjust' and p.resource_key is null
   and not exists (select 1 from public.role_permissions q where q.role = p.role and q.page_key = 'stk-daily');

-- ทุกวัน 11:30 เวลาไทย (04:30 UTC)
select cron.unschedule('stock-daily-remind') where exists (select 1 from cron.job where jobname = 'stock-daily-remind');
select cron.schedule('stock-daily-remind', '30 4 * * *', 'select private.stock_daily_remind();');
