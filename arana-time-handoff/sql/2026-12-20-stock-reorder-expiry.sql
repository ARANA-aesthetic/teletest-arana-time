-- แอป ARANA Staff: "ควรสั่งของ" + "ใกล้หมดอายุ" (ออม 20/12/2569)
-- ควรสั่ง = ของที่ใช้บ่อย (ใช้ >= 4 วันใน 30 วัน) และเหลือใช้ได้ไม่ถึง 14 วัน (คิดจากที่ใช้จริง 30 วันล่าสุด)
--   ใช้จริง = ตัดใช้บริการ + เบิก + ขาย − คืน · เห็นเฉพาะ กรรมการบริษัท / ผู้จัดการเขต / หัวหน้าฝ่ายปฏิบัติการ
--   ตัวเลข 4 วัน / 14 วัน = ค่าเริ่มต้น (BUSINESS OWNER DECISION เปลี่ยนได้)
-- ใกล้หมดอายุ = ล็อตที่ยังมีของ และหมดอายุภายใน 60 วัน (รวมที่หมดอายุแล้ว)
--   ผู้บริหาร/ผู้จัดการ/บัญชี/ที่ปรึกษา = ทุกสาขา · ผู้ช่วยแพทย์/ทรีทเม้นท์/Beauty Consult/พี่เลี้ยง = สาขาตัวเอง · ตำแหน่งอื่นไม่เห็น
-- นับเฉพาะรายการที่อยู่ในรายการเช็กสต็อกประจำวัน (stock_daily_track) — ไม่รวมตัวนับช็อตเครื่อง (N 3.0, W 6.0 ฯลฯ)
-- อ่านอย่างเดียว ไม่แก้ยอดสต็อก

create or replace function private.stock_reorder(p_branch text default null)
returns jsonb language sql stable security definer set search_path to '' as $$
  with today as (select (now() at time zone 'Asia/Bangkok')::date d),
  br as (select b.name from arana_time.branches b where b.name <> 'Back Office' and (p_branch is null or b.name = p_branch)),
  mv as (
    select coalesce(m.from_branch, m.to_branch) branch, m.stock_item_id, m.move_date,
           case when m.move_type in ('ตัดใช้บริการ', 'withdraw', 'sale') then m.qty else -m.qty end q
      from public.stock_movements m, today
     where m.move_date > today.d - 30 and m.stock_item_id is not null
       and m.move_type in ('ตัดใช้บริการ', 'withdraw', 'sale', 'service_usage_return', 'withdraw_return', 'sale_return')
  ),
  use as (
    select branch, stock_item_id, sum(q) / 30.0 per_day,
           count(distinct move_date) filter (where q > 0) use_days
      from mv group by 1, 2
  ),
  x as (
    select br.name branch, i.id, i.name, i.unit,
           coalesce(nullif(i.qty_by_branch ->> br.name, '')::numeric, 0) qty,
           u.per_day, u.use_days
      from br join use u on u.branch = br.name
      join public.stock_items i on i.id = u.stock_item_id and coalesce(i.is_active, true)
      join public.stock_daily_track t on t.stock_item_id = i.id
     where u.use_days >= 4 and u.per_day > 0
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'branch', branch, 'id', id, 'name', name, 'unit', unit, 'qty', qty,
      'per_day', round(per_day, 1), 'days_left', case when qty <= 0 then 0 else floor(qty / per_day) end
    ) order by (qty <= 0) desc, qty / per_day, branch, name), '[]'::jsonb)
  from x where qty <= 0 or qty / per_day < 14;
$$;

create or replace function private.stock_expiry(p_branch text default null)
returns jsonb language sql stable security definer set search_path to '' as $$
  with today as (select (now() at time zone 'Asia/Bangkok')::date d)
  select coalesce(jsonb_agg(jsonb_build_object(
      'branch', l.branch, 'id', i.id, 'name', i.name, 'unit', i.unit, 'lot', l.lot_number,
      'qty', l.qty, 'expiry', l.expiry_date, 'days', l.expiry_date - today.d
    ) order by l.expiry_date, l.branch, i.name), '[]'::jsonb)
  from public.stock_lots l join public.stock_items i on i.id = l.stock_item_id
  join public.stock_daily_track t on t.stock_item_id = i.id, today
  where coalesce(l.qty, 0) > 0 and l.expiry_date is not null and l.expiry_date <= today.d + 60
    and coalesce(i.is_active, true) and l.branch <> 'Back Office'
    and (p_branch is null or l.branch = p_branch);
$$;

create or replace function public.portal_stock_alerts(p_token text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb; r text; jt text; br text; boss boolean;
begin
  v := private.portal_check(p_token, false);
  if not coalesce((v->>'ok')::boolean, false) then
    return jsonb_build_object('ok', false, 'error', coalesce(v->>'error', 'SESSION_EXPIRED'));
  end if;
  jt := btrim(coalesce(v->>'job_title', ''));
  r := private.stock_daily_role(jt);
  if r = 'none' then return jsonb_build_object('ok', true, 'role', 'none'); end if;
  boss := jt in ('กรรมการบริษัท', 'ผู้จัดการเขต', 'หัวหน้าฝ่ายปฏิบัติการ');
  br := nullif(btrim(coalesce(v->>'branch', '')), '');
  if r = 'all' then
    return jsonb_build_object('ok', true, 'role', r, 'scope', 'all', 'can_reorder', boss,
      'reorder', case when boss then private.stock_reorder(null) else '[]'::jsonb end,
      'expiry', private.stock_expiry(null));
  end if;
  if br is null or br = 'Back Office' then
    return jsonb_build_object('ok', true, 'role', r, 'scope', 'none', 'can_reorder', false, 'reorder', '[]'::jsonb, 'expiry', '[]'::jsonb);
  end if;
  return jsonb_build_object('ok', true, 'role', r, 'scope', 'branch', 'branch', br, 'can_reorder', false,
    'reorder', '[]'::jsonb, 'expiry', private.stock_expiry(br));
end $$;

revoke all on function private.stock_reorder(text) from public, anon, authenticated;
revoke all on function private.stock_expiry(text) from public, anon, authenticated;
revoke all on function public.portal_stock_alerts(text) from public;
grant execute on function public.portal_stock_alerts(text) to anon, authenticated;
