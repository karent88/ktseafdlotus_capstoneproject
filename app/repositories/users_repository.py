from app.database import get_supabase


def find_user(user_id: str) -> dict | None:
    response = (get_supabase().table("users_list").select("id,email,user_id,password_hash,user_role")
                .eq("user_id", user_id).limit(1).execute())
    return response.data[0] if response.data else None
