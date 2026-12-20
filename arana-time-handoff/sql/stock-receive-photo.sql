-- สำเนาจาก ERP supabase/migrations/20261220000484_stock_receive_photo.sql (ใช้กับหน้า รับของเข้า ในแอปสตาฟ) · รันที่ ERP ครั้งเดียว
-- รับของเข้าด้วยรูป (ออม 20/12/2569)
--   คนที่ได้รับมอบหมาย (ตาราง stock_receive_people · ดู docs/updates/2026-12-20-stock-receive-people.md) ส่งจากแอปสตาฟ:
--     ต่อสินค้า 1 รายการ: รูปด้านหน้า (ชื่อ ยี่ห้อ จำนวน) + รูปด้านหลัง (วันหมดอายุ / Lot) · ใบส่งของ (ถ้ามี)
--     AI อ่านรูปช่วยกรอก (ชื่อสินค้า จำนวน Lot วันหมดอายุ) → คนส่งตรวจ/แก้ แล้วกดส่ง
--   ยังไม่เข้าสต็อก · ฝ่ายบัญชียืนยันในหน้า ERP "รับของเข้าจากรูป" แล้วรับเข้าด้วยหน้า "รับเข้าสินค้า" (ใบสั่งซื้อ) เดิม
--     → กด "รับเข้าแล้ว" พร้อมเลขใบรับสินค้า (GR) หรือ "ไม่รับ" พร้อมเหตุผล
--   รูปเก็บที่ storage stock-receive-photos (แอปอัปโหลดได้เฉพาะโฟลเดอร์วันนี้ · อ่านได้เฉพาะผู้ใช้ ERP)

create table if not exists public.stock_receive_people (
  erp_employee_id uuid primary key references public.employees(id) on delete cascade,
  added_by text,
  created_at timestamptz not null default now()
);

create table if not exists public.stock_receive_reports (
  id bigserial primary key,
  branch text not null,
  submitted_at timestamptz not null default now(),
  submitted_by text,
  at_employee_id text,
  erp_employee_id uuid,
  supplier text,
  invoice_path text,
  note text,
  status text not null default 'pending' check (status in ('pending', 'received', 'rejected')),
  gr_no text,
  reviewed_by text,
  reviewed_at timestamptz,
  review_note text
);
create index if not exists stock_receive_reports_status_idx on public.stock_receive_reports (status, submitted_at desc);

create table if not exists public.stock_receive_lines (
  id bigserial primary key,
  report_id bigint not null references public.stock_receive_reports(id) on delete cascade,
  stock_item_id uuid references public.stock_items(id) on delete set null,
  item_text text,
  brand text,
  qty numeric,
  unit text,
  lot text,
  expiry_date date,
  front_path text not null,
  back_path text not null,
  ai jsonb
);
create index if not exists stock_receive_lines_report_idx on public.stock_receive_lines (report_id);

alter table public.stock_receive_people enable row level security;
alter table public.stock_receive_reports enable row level security;
alter table public.stock_receive_lines enable row level security;
drop policy if exists srp_read on public.stock_receive_people;
create policy srp_read on public.stock_receive_people for select to authenticated using (public.is_clinic_staff(auth.uid()));
drop policy if exists srp_write on public.stock_receive_people;
create policy srp_write on public.stock_receive_people for all to authenticated
  using (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance'))
  with check (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance'));
drop policy if exists srr_read on public.stock_receive_reports;
create policy srr_read on public.stock_receive_reports for select to authenticated using (public.is_clinic_staff(auth.uid()));
drop policy if exists srl_read on public.stock_receive_lines;
create policy srl_read on public.stock_receive_lines for select to authenticated using (public.is_clinic_staff(auth.uid()));
grant select on public.stock_receive_people, public.stock_receive_reports, public.stock_receive_lines to authenticated;
grant insert, delete on public.stock_receive_people to authenticated;

-- รายชื่อตั้งต้น 15 คน (ออม 20/12/2569)
insert into public.stock_receive_people (erp_employee_id, added_by)
select e.id, 'ตั้งต้น (00484)' from public.employees e
 where coalesce(e.active, true)
   and regexp_replace(btrim(e.full_name), '\s+', ' ', 'g') in (
     'มาริสา อ่อนพล', 'ทิพาศรี สุขประเสริฐ', 'นิศาชล บุญรอด', 'อุ้มบุญ แก้วเขียว', 'อรพรรณ จบศรี',
     'ไอรินลดา ช่างผาสุข', 'ชนิศา เดชเรืองศรี', 'ศศิวิมล เกตุดำ',
     'กนกพร จันทร์โพธิ์', 'ศิริวิมล มณีเขียว', 'แพรวัลย์ ปิ่นสากล',
     'ปุญญิสา บุญศรีกุล', 'พันธิภา ประสงค์เจริญ', 'จันบาล วงค์ปางมูล', 'อารียา สีเอื้อย')
on conflict do nothing;

-- ที่เก็บรูป
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('stock-receive-photos', 'stock-receive-photos', false, 5242880, array['image/*'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
drop policy if exists srph_anon_insert on storage.objects;
create policy srph_anon_insert on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'stock-receive-photos'
    and (storage.foldername(name))[1] = to_char((now() at time zone 'Asia/Bangkok')::date, 'YYYY-MM-DD'));
drop policy if exists srph_read on storage.objects;
create policy srph_read on storage.objects for select to authenticated
  using (bucket_id = 'stock-receive-photos' and public.is_clinic_staff((select auth.uid())));

-- ข้อมูลสำหรับหน้ารับของในแอปสตาฟ: สิทธิ์ · สาขา · รายชื่อสินค้า (ไว้เลือก) · รายการที่ส่งล่าสุด
create or replace function public.portal_stock_receive_info(p_token text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; ok boolean;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', coalesce(v->>'error', 'SESSION_EXPIRED')); end if;
  select exists (select 1 from public.stock_receive_people p where p.erp_employee_id = nullif(v->>'erp_employee_id', '')::uuid) into ok;
  if not ok then return jsonb_build_object('ok', true, 'allowed', false); end if;
  return jsonb_build_object('ok', true, 'allowed', true, 'name', coalesce(nullif(v->>'nickname', ''), v->>'name'),
    'branch', nullif(v->>'branch', ''),
    'branches', (select coalesce(jsonb_agg(b.name order by b.name), '[]'::jsonb) from arana_time.branches b where b.name <> 'Back Office'),
    'date', (now() at time zone 'Asia/Bangkok')::date,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'unit', i.unit) order by i.name), '[]'::jsonb)
                from public.stock_items i where coalesce(i.is_active, true)),
    'recent', (select coalesce(jsonb_agg(x order by x->>'submitted_at' desc), '[]'::jsonb) from (
       select jsonb_build_object('id', r.id, 'branch', r.branch, 'submitted_at', r.submitted_at, 'status', r.status, 'gr_no', r.gr_no,
         'review_note', r.review_note, 'lines', (select count(*) from public.stock_receive_lines l where l.report_id = r.id)) x
         from public.stock_receive_reports r where r.erp_employee_id = nullif(v->>'erp_employee_id', '')::uuid
         order by r.submitted_at desc limit 10) z));
end $$;

-- ส่งรายการรับของ (ยังไม่เข้าสต็อก) · ตรวจว่ารูปอยู่ในที่เก็บวันนี้จริง
create or replace function public.portal_stock_receive_submit(p_token text, p_report jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v jsonb; br text; today text := to_char((now() at time zone 'Asia/Bangkok')::date, 'YYYY-MM-DD'); rid bigint; l jsonb; n int := 0;
        inv text; fp text; bp text; sid uuid; ex date; q numeric; msg text := ''; nm text;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'SESSION_EXPIRED'); end if;
  if not exists (select 1 from public.stock_receive_people p where p.erp_employee_id = nullif(v->>'erp_employee_id', '')::uuid) then
    return jsonb_build_object('ok', false, 'error', 'NOT_ALLOWED');
  end if;
  br := nullif(btrim(coalesce(p_report->>'branch', '')), '');
  if br is null or not exists (select 1 from arana_time.branches b where b.name = br and b.name <> 'Back Office') then
    return jsonb_build_object('ok', false, 'error', 'NO_BRANCH');
  end if;
  if jsonb_typeof(p_report->'lines') <> 'array' or jsonb_array_length(p_report->'lines') = 0 then return jsonb_build_object('ok', false, 'error', 'EMPTY'); end if;
  inv := nullif(btrim(coalesce(p_report->>'invoice_path', '')), '');
  if inv is not null and not exists (select 1 from storage.objects o where o.bucket_id = 'stock-receive-photos' and o.name = inv) then inv := null; end if;
  insert into public.stock_receive_reports (branch, submitted_by, at_employee_id, erp_employee_id, supplier, invoice_path, note)
    values (br, coalesce(nullif(v->>'nickname', ''), v->>'name'), v->>'at_employee_id', nullif(v->>'erp_employee_id', '')::uuid,
            left(nullif(btrim(coalesce(p_report->>'supplier', '')), ''), 200), inv, left(nullif(btrim(coalesce(p_report->>'note', '')), ''), 500))
    returning id into rid;
  for l in select * from jsonb_array_elements(p_report->'lines') loop
    fp := nullif(btrim(coalesce(l->>'front_path', '')), '');
    bp := nullif(btrim(coalesce(l->>'back_path', '')), '');
    if fp is null or bp is null
       or not exists (select 1 from storage.objects o where o.bucket_id = 'stock-receive-photos' and o.name = fp and split_part(o.name, '/', 1) = today)
       or not exists (select 1 from storage.objects o where o.bucket_id = 'stock-receive-photos' and o.name = bp and split_part(o.name, '/', 1) = today) then
      raise exception 'รายการที่ % ต้องมีรูปด้านหน้าและด้านหลังที่ถ่ายวันนี้', n + 1;
    end if;
    begin sid := nullif(l->>'stock_item_id', '')::uuid; exception when others then sid := null; end;
    if sid is not null and not exists (select 1 from public.stock_items i where i.id = sid) then sid := null; end if;
    begin ex := nullif(l->>'expiry_date', '')::date; exception when others then ex := null; end;
    begin q := nullif(l->>'qty', '')::numeric; exception when others then q := null; end;
    if q is null or q <= 0 then raise exception 'รายการที่ % ต้องใส่จำนวน', n + 1; end if;
    if sid is null and nullif(btrim(coalesce(l->>'item_text', '')), '') is null then raise exception 'รายการที่ % ต้องใส่ชื่อสินค้า', n + 1; end if;
    insert into public.stock_receive_lines (report_id, stock_item_id, item_text, brand, qty, unit, lot, expiry_date, front_path, back_path, ai)
      values (rid, sid, left(nullif(btrim(coalesce(l->>'item_text', '')), ''), 200), left(nullif(btrim(coalesce(l->>'brand', '')), ''), 100), q,
              left(nullif(btrim(coalesce(l->>'unit', '')), ''), 50), left(nullif(btrim(coalesce(l->>'lot', '')), ''), 100), ex, fp, bp,
              case when jsonb_typeof(l->'ai') = 'object' then l->'ai' else null end);
    select coalesce(i.name, l->>'item_text') into nm from (select 1) d left join public.stock_items i on i.id = sid;
    msg := msg || E'\n* ' || coalesce(nm, '-') || ' ' || trim(to_char(q, 'FM999G999G990D##')) || coalesce(' ' || nullif(l->>'unit', ''), '')
      || coalesce(' · Lot ' || nullif(l->>'lot', ''), '') || coalesce(' · หมดอายุ ' || to_char(ex, 'DD/MM/') || (extract(year from ex)::int + 543), '');
    n := n + 1;
  end loop;
  perform private.stock_alert_send(br, 'รับของเข้า (รอบัญชียืนยัน) | ARANA CLINIC สาขา' || br || E'\n'
    || 'ส่งโดย ' || coalesce(nullif(v->>'nickname', ''), v->>'name', '-') || ' · ' || n || ' รายการ' || msg);
  return jsonb_build_object('ok', true, 'id', rid, 'lines', n);
end $$;

-- ERP: บัญชียืนยัน (รับเข้าจริงทำที่หน้า "รับเข้าสินค้า" เดิม)
create or replace function public.stock_receive_review(p_id bigint, p_status text, p_gr_no text default null, p_note text default null)
returns void language plpgsql security definer set search_path to '' as $$
declare who text;
begin
  if not (public.has_role(auth.uid(), 'owner') or public.has_role(auth.uid(), 'finance')) then raise exception 'ยืนยันรับของได้เฉพาะฝ่ายบัญชี'; end if;
  if p_status not in ('received', 'rejected', 'pending') then raise exception 'สถานะไม่ถูกต้อง'; end if;
  if p_status = 'rejected' and nullif(btrim(coalesce(p_note, '')), '') is null then raise exception 'ใส่เหตุผลที่ไม่รับ'; end if;
  select coalesce(nullif(p.full_name, ''), u.email) into who from auth.users u left join public.profiles p on p.id = u.id where u.id = auth.uid();
  update public.stock_receive_reports
     set status = p_status, gr_no = case when p_status = 'received' then left(nullif(btrim(coalesce(p_gr_no, '')), ''), 50) else null end,
         review_note = left(nullif(btrim(coalesce(p_note, '')), ''), 300),
         reviewed_by = case when p_status = 'pending' then null else who end,
         reviewed_at = case when p_status = 'pending' then null else now() end
   where id = p_id;
  if not found then raise exception 'ไม่พบรายการ'; end if;
end $$;

revoke all on function public.portal_stock_receive_info(text) from public;
revoke all on function public.portal_stock_receive_submit(text, jsonb) from public;
grant execute on function public.portal_stock_receive_info(text) to anon, authenticated;
grant execute on function public.portal_stock_receive_submit(text, jsonb) to anon, authenticated;
revoke all on function public.stock_receive_review(bigint, text, text, text) from public, anon;
grant execute on function public.stock_receive_review(bigint, text, text, text) to authenticated;

-- สิทธิ์หน้า ERP "รับของเข้าจากรูป" (stk-recv-photo): เหมือนหน้า "รับเข้าสินค้า"
insert into public.role_permissions (role, page_key, can_view, can_edit, can_delete)
select role, 'stk-recv-photo', can_view, can_edit, false from public.role_permissions p
 where p.page_key = 'stk-recv' and p.resource_key is null
   and not exists (select 1 from public.role_permissions q where q.role = p.role and q.page_key = 'stk-recv-photo');
