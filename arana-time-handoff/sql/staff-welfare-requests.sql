-- สวัสดิการพนักงาน: ขอใช้สิทธิ์ทรีทเม้นต์ฟรี (ออม 16/12/2569)
-- กติกา: เดือนละ 2 ครั้ง · นับวันที่ 1–สิ้นเดือน (ตามวันที่ใช้บริการ) · ไม่ยกยอด
--        บริการ: ทรีทเม้นหน้า / เลเซอร์ขนหน้าใส / Pico · พนักงานขอในแอป → หัวหน้าอนุมัติ (หน้าอนุมัติเดียวกับใบลา)
-- ฐานข้อมูลกันเกินโควต้าเอง (นับคำขอที่รออนุมัติ + อนุมัติแล้ว) ไม่ใช่แค่หน้าจอ
-- รูปแบบสิทธิ์ตาราง: เหมือน branch_transfers (แอป Staff เขียนผ่าน anon key)
set search_path to arana_time;

create table if not exists welfare_requests (
  id text primary key,
  employee_id text references employees(id) on delete set null,  -- ลบพนักงานถาวรแล้วประวัติยังอยู่ (เหมือนตารางอื่น)
  kind text not null default 'treatment',
  service text not null,
  use_date date not null,
  month_key text not null,                 -- YYYY-MM ของ use_date (ระบบตั้งให้)
  note text,
  status text not null default 'pending',  -- pending / approved / rejected / cancelled
  requested_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by text,
  reject_reason text,
  constraint welfare_requests_status_chk check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  constraint welfare_requests_service_chk check (kind <> 'treatment' or service in ('ทรีทเม้นหน้า', 'เลเซอร์ขนหน้าใส', 'Pico'))
);
create index if not exists welfare_requests_emp_month_idx on welfare_requests (employee_id, kind, month_key);
create index if not exists welfare_requests_status_idx on welfare_requests (status) where status = 'pending';

alter table welfare_requests enable row level security;
do $$ begin
  create policy "allow anon full access" on welfare_requests for all using (true) with check (true);
exception when duplicate_object then null; end $$;

-- ตั้ง month_key จาก use_date + กันเกินเดือนละ 2 ครั้ง
create or replace function welfare_requests_guard() returns trigger
language plpgsql
set search_path to arana_time, pg_catalog
as $$
declare n int;
begin
  new.month_key := to_char(new.use_date, 'YYYY-MM');
  if new.kind = 'treatment' and new.status in ('pending', 'approved') then
    select count(*) into n from welfare_requests
     where employee_id = new.employee_id and kind = new.kind and month_key = new.month_key
       and status in ('pending', 'approved') and id <> new.id;
    if n >= 2 then
      raise exception 'ใช้สิทธิ์ทรีทเม้นต์ฟรีเดือน % ครบ 2 ครั้งแล้ว', new.month_key;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists welfare_requests_guard_trg on welfare_requests;
create trigger welfare_requests_guard_trg before insert or update on welfare_requests
  for each row execute function welfare_requests_guard();

grant select, insert, update on welfare_requests to anon, authenticated;
