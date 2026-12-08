from app.database import get_supabase
from app.security import safe_internal_path


def menu_for_role(role: str) -> list[dict]:
    response = (get_supabase().table("users_menu_list")
                .select("id,created_at,user_role,menu_item_name,menu_item_order_no,menu_item_url")
                .order("menu_item_order_no", desc=False)
                .order("menu_item_name", desc=False)
                .eq("user_role", role).execute())
    entries = []
    for row in response.data or []:
        path = safe_internal_path(row.get("menu_item_url"))
        name = row.get("menu_item_name")
        if path and isinstance(name, str) and name.strip():
            entries.append({"name": name.strip(), "url": path})
    return entries
