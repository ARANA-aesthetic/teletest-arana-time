-- ยืมกล้อง: เปลี่ยนเป็นปีละ 4 ครั้ง ไตรมาสละ 1 ครั้ง + คืนกล้องต้องถ่ายรูป (ออม 20/12/2569)
-- เดิม (staff-welfare-requests.sql): คนละ 2 ครั้งต่อปี
-- ใหม่: นับตามวันที่ยืม · ไตรมาส ม.ค.–มี.ค. / เม.ย.–มิ.ย. / ก.ค.–ก.ย. / ต.ค.–ธ.ค. ไตรมาสละ 1 ครั้ง (รออนุมัติ + อนุมัติแล้ว)
-- คืนกล้อง: พนักงานถ่ายรูปกล้องด้านหน้า + ด้านหลัง (เห็นจอ/ฟิล์มกันรอยว่าไม่แตก) + รูปที่ถ่ายด้วยกล้อง 3 รูป (ทำรีวิว) → ส่งเข้ากลุ่ม Telegram อนุมัติของสาขา
--           เก็บ file_id ของ Telegram ไว้ใน return_photos → หัวหน้ากดยืนยันการคืน (return_status pending → approved / rejected)
-- ไม่ลบ/เปลี่ยนคอลัมน์เดิม
set search_path to arana_time;

alter table welfare_requests add column if not exists returned_at timestamptz;
alter table welfare_requests add column if not exists return_photos jsonb;          -- {"camera":[หน้า, หลัง], "review":[file_id x3]}
alter table welfare_requests add column if not exists return_status text;           -- null / pending / approved / rejected
alter table welfare_requests add column if not exists return_decided_at timestamptz;
alter table welfare_requests add column if not exists return_decided_by text;
alter table welfare_requests add column if not exists return_note text;
do $$ begin
  alter table welfare_requests add constraint welfare_requests_return_status_chk
    check (return_status is null or return_status in ('pending', 'approved', 'rejected'));
exception when duplicate_object then null; end $$;
create index if not exists welfare_requests_return_pending_idx on welfare_requests (return_status) where return_status = 'pending';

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
  -- ยืมกล้อง: ไตรมาสละ 1 ครั้ง (ปีละ 4)
  -- เช็กเฉพาะตอนขอใหม่ / เปลี่ยนวันยืม / เปลี่ยนสถานะ (ไม่ขวางตอนบันทึกคืนกล้อง ของคำขอเก่าที่อนุมัติไว้ตามกติกาเดิม)
  if new.kind = 'camera' and new.status in ('pending', 'approved')
     and (tg_op = 'INSERT' or new.use_date is distinct from old.use_date or new.status is distinct from old.status) then
    select count(*) into n from welfare_requests
     where employee_id = new.employee_id and kind = 'camera'
       and extract(year from use_date) = extract(year from new.use_date)
       and extract(quarter from use_date) = extract(quarter from new.use_date)
       and status in ('pending', 'approved') and id <> new.id;
    if n >= 1 then
      raise exception 'ใช้สิทธิ์ยืมกล้องไตรมาส % ปี % แล้ว', extract(quarter from new.use_date), extract(year from new.use_date);
    end if;
  end if;
  -- คืนกล้อง: ต้องมีรูปกล้องหน้า + หลัง (2 รูป) + รูปรีวิว 3 รูป
  if new.kind = 'camera' and new.return_status = 'pending' and (tg_op = 'INSERT' or old.return_status is distinct from 'pending') then
    if jsonb_array_length(coalesce(new.return_photos->'camera', '[]'::jsonb)) < 2
       or jsonb_array_length(coalesce(new.return_photos->'review', '[]'::jsonb)) < 3 then
      raise exception 'คืนกล้องต้องแนบรูปกล้องด้านหน้า + ด้านหลัง และรูปรีวิว 3 รูป';
    end if;
  end if;
  return new;
end $$;
