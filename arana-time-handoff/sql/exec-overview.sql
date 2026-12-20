-- สำเนาจาก ERP supabase/migrations/20261220000485_exec_overview.sql (ภาพรวมผู้บริหารในแอปสตาฟ) · รันที่ ERP ครั้งเดียว
-- ภาพรวมงานพนักงานวันนี้ สำหรับผู้บริหาร (ออม 20/12/2569) — แอปสตาฟ
--   เห็นได้เฉพาะ กรรมการบริษัท 2 คน (กุลวรินทร์ = MVP1 · ฐณรินทร์ = MVP2) · อ่านอย่างเดียว ไม่แก้ข้อมูล
--   ต่อสาขา: เข้างานแล้ว / สาย / ลา / ยังไม่สแกน (ไม่นับวันหยุดประจำสัปดาห์และคนที่ไม่ต้องสแกน)
--            ปิดแอร์ · ความสะอาด (จุดที่ทำแล้ว/ทั้งหมด) · เช็กสต็อกยา/ทรีตเมนต์ · รอบัญชีตรวจสต็อก · รับของรอยืนยัน
--   ทั้งบริษัท: ใบลา / OT / สวัสดิการ ที่รออนุมัติ
--   เช็กลิสต์ตรวจสต็อกประจำเดือน: ผู้จัดการเขต 2 ครั้ง · บัญชี 1 ครั้ง · พี่เจนหรือพี่ออม 1 ครั้ง + แต่ละสาขาตรวจแล้วโดยใคร
--   ต้องรันหลัง 00483 (เช็กสต็อก) และ 00484 (รับของเข้า)

create or replace function public.portal_exec_overview(p_token text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; today date := (now() at time zone 'Asia/Bangkok')::date; dow int; out jsonb;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'error', 'SESSION_EXPIRED'); end if;
  if btrim(coalesce(v->>'job_title', '')) <> 'กรรมการบริษัท' then return jsonb_build_object('ok', false, 'error', 'NOT_ALLOWED'); end if;
  dow := extract(dow from today)::int; -- 0 = อาทิตย์ (ตรงกับแอป)
  with emp as (
    select e.id, e.branch_id, coalesce(nullif(e.nickname, ''), e.name) nm
      from arana_time.employees e
     where coalesce(e.active, true) and (e.resign_date is null or e.resign_date >= today)
       and not coalesce(e.skip_scan, false) and not (dow = any(coalesce(e.weekly_off_days, '{}'::int[])))
  ), lv as (
    select distinct l.employee_id from arana_time.leaves l
     where l.status = 'approved' and l.from_date <= today and coalesce(l.to_date, l.from_date) >= today
  ), lg as (
    select g.* from arana_time.logs g where (g.time at time zone 'Asia/Bangkok')::date = today
  ), ins as (
    select g.employee_id, min(g.time) t, max(coalesce(g.late_minutes, 0)) late from lg g where g.type = 'IN' group by 1
  )
  select jsonb_build_object('ok', true, 'date', today,
    -- ชื่อที่ขึ้นในแอป: กุลวรินทร์ = MVP1 · ฐณรินทร์ = MVP2 (ออม 20/12/2569)
    'name', case when btrim(coalesce(v->>'name', '')) like 'กุลวรินทร์%' then 'MVP1'
                 when btrim(coalesce(v->>'name', '')) like 'ฐณรินทร์%' then 'MVP2'
                 else coalesce(nullif(v->>'nickname', ''), v->>'name') end,
    'branches', coalesce((select jsonb_agg(jsonb_build_object(
        'name', b.name,
        'closed', dow = any(coalesce(b.weekly_off_days, '{}'::int[])),
        'staff', (select count(*) from emp where emp.branch_id = b.id),
        'in', (select count(*) from emp join ins on ins.employee_id = emp.id where emp.branch_id = b.id),
        'late', (select coalesce(jsonb_agg(emp.nm || ' ' || ins.late || ' นาที' order by ins.late desc), '[]'::jsonb)
                   from emp join ins on ins.employee_id = emp.id where emp.branch_id = b.id and ins.late > 0),
        'leave', (select coalesce(jsonb_agg(emp.nm order by emp.nm), '[]'::jsonb) from emp join lv on lv.employee_id = emp.id where emp.branch_id = b.id),
        'missing', (select coalesce(jsonb_agg(emp.nm order by emp.nm), '[]'::jsonb) from emp
                     where emp.branch_id = b.id and not exists (select 1 from ins where ins.employee_id = emp.id)
                       and not exists (select 1 from lv where lv.employee_id = emp.id)),
        'ac_done', (select count(distinct g.ac_point_id) from lg g where g.type = 'AC' and g.branch_id = b.id),
        'ac_total', jsonb_array_length(coalesce(b.ac_points, '[]'::jsonb)),
        'clean_done', (select count(distinct g.clean_point_id) from lg g where g.type = 'CLEAN' and g.branch_id = b.id),
        'clean_total', jsonb_array_length(coalesce(b.cleaning_points, '[]'::jsonb)),
        'stock_med', (select to_char(c.submitted_at at time zone 'Asia/Bangkok', 'HH24:MI') from public.stock_daily_checks c
                       where c.branch = b.name and c.kind = 'daily' and c.check_group = 'med' and c.check_date = today),
        'stock_treatment', (select to_char(c.submitted_at at time zone 'Asia/Bangkok', 'HH24:MI') from public.stock_daily_checks c
                       where c.branch = b.name and c.kind = 'daily' and c.check_group = 'treatment' and c.check_date = today),
        'stock_pending', (select count(*) from public.stock_daily_check_lines l join public.stock_daily_checks c on c.id = l.check_id
                           where c.branch = b.name and l.review_status = 'pending'),
        'receive_pending', (select count(*) from public.stock_receive_reports r where r.branch = b.name and r.status = 'pending'),
        -- ตรวจสต็อกประจำเดือนของสาขานี้ (ใคร · วันไหน)
        'audits', (select coalesce(jsonb_agg(coalesce(c.submitted_by, '-') || ' ' || to_char(c.check_date, 'DD/MM') order by c.check_date), '[]'::jsonb)
                     from public.stock_daily_checks c where c.kind = 'audit' and c.branch = b.name and date_trunc('month', c.check_date) = date_trunc('month', today))
      ) order by b.name) from arana_time.branches b where b.name <> 'Back Office'), '[]'::jsonb),
    -- เช็กลิสต์ตรวจสต็อกประจำเดือน: ผู้จัดการเขต คนละ 2 ครั้ง · บัญชี 1 ครั้ง · พี่เจนหรือพี่ออม 1 ครั้ง
    'audit_month', jsonb_build_object(
      'managers', (select coalesce(jsonb_agg(jsonb_build_object('name', coalesce(nullif(e.nickname, ''), e.name), 'need', 2,
                     'done', (select count(*) from public.stock_daily_checks c where c.kind = 'audit' and c.at_employee_id = e.id and date_trunc('month', c.check_date) = date_trunc('month', today)),
                     'branches', (select coalesce(jsonb_agg(c.branch || ' ' || to_char(c.check_date, 'DD/MM') order by c.check_date), '[]'::jsonb) from public.stock_daily_checks c
                                   where c.kind = 'audit' and c.at_employee_id = e.id and date_trunc('month', c.check_date) = date_trunc('month', today)))), '[]'::jsonb)
                   from arana_time.employees e where coalesce(e.active, true) and btrim(coalesce(e.job_title, '')) = 'ผู้จัดการเขต'),
      'accounting', (select coalesce(jsonb_agg(coalesce(c.submitted_by, '-') || ' สาขา' || c.branch || ' ' || to_char(c.check_date, 'DD/MM') order by c.check_date), '[]'::jsonb)
                       from public.stock_daily_checks c where c.kind = 'audit' and c.audit_group = 'accounting' and date_trunc('month', c.check_date) = date_trunc('month', today)),
      'exec', (select coalesce(jsonb_agg(coalesce(c.submitted_by, '-') || ' สาขา' || c.branch || ' ' || to_char(c.check_date, 'DD/MM') order by c.check_date), '[]'::jsonb)
                 from public.stock_daily_checks c where c.kind = 'audit' and c.audit_group = 'exec' and date_trunc('month', c.check_date) = date_trunc('month', today))),
    'pending', jsonb_build_object(
      'leaves', (select count(*) from arana_time.leaves l where l.status = 'pending'),
      'ot', (select count(*) from arana_time.ot_requests o where o.status = 'pending'),
      'welfare', (select count(*) from arana_time.welfare_requests w where w.status = 'pending' or w.return_status = 'pending'))
  ) into out;
  return out;
end $$;
revoke all on function public.portal_exec_overview(text) from public;
grant execute on function public.portal_exec_overview(text) to anon, authenticated;
